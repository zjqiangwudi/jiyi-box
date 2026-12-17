import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/engine/magnet_api.dart';
import '../../core/engine/native_bridge.dart';
import '../../core/models/torrent_models.dart';
import '../../core/utils/local_opener.dart';
import '../nas/nas_controller.dart';

enum EngineBootState { starting, ready, failed }

enum MagnetTargetMode { local, nas }

class MagnetController extends ChangeNotifier {
  MagnetController({this.nasController}) {
    nasController?.addListener(_handleNasChanged);
  }

  final NasController? nasController;

  EngineBootState bootState = EngineBootState.starting;
  String? bootError;
  int? enginePort;

  String downloadDir = '';
  String persistenceDir = '';
  String _configFilePath = '';

  MagnetApiClient? _localApi;
  MagnetApiClient? _nasApi;
  String? _nasApiSignature;
  Timer? _pollTimer;

  MagnetTargetMode targetMode = MagnetTargetMode.local;

  List<TorrentTask> _localTasks = const [];
  List<TorrentTask> _nasTasks = const [];
  bool isInspecting = false;
  bool isSubmitting = false;

  bool get isNasConnected => nasController?.isConnected ?? false;
  bool get isNasMode => targetMode == MagnetTargetMode.nas && isNasConnected;

  List<TorrentTask> get tasks => isNasMode ? _nasTasks : _localTasks;

  bool get isActiveTargetReady => isNasMode
      ? (_syncNasApi() != null)
      : (bootState == EngineBootState.ready && _localApi != null);

  void _handleNasChanged() {
    if (!isNasConnected) {
      _nasApi = null;
      _nasApiSignature = null;
      _nasTasks = const [];
      if (targetMode == MagnetTargetMode.nas) {
        targetMode = MagnetTargetMode.local;
      }
      notifyListeners();
      return;
    }

    _syncNasApi();
    if (targetMode == MagnetTargetMode.nas) {
      refreshTasks(silent: true);
    }
    notifyListeners();
  }

  MagnetApiClient? _syncNasApi() {
    final nas = nasController;
    if (nas == null || !nas.isConnected || nas.config == null) {
      _nasApi = null;
      _nasApiSignature = null;
      return null;
    }
    final sig = '${nas.config!.normalizedBaseUrl}|${nas.config!.token}';
    if (_nasApi != null && _nasApiSignature == sig) {
      return _nasApi;
    }
    _nasApiSignature = sig;
    _nasApi = nas.createMagnetApiClient();
    return _nasApi;
  }

  Future<void> setTargetMode(MagnetTargetMode mode) async {
    if (mode == MagnetTargetMode.nas && !isNasConnected) {
      throw const EngineApiException('请先在「NAS 空间」登录连接 NAS 服务端');
    }
    if (targetMode == mode) return;
    targetMode = mode;
    notifyListeners();
    await refreshTasks(silent: true);
  }

  Future<void> initialize() async {
    bootState = EngineBootState.starting;
    bootError = null;
    notifyListeners();

    try {
      final resolvedDirs = await _resolveDirectories();
      downloadDir = resolvedDirs.$1;
      persistenceDir = resolvedDirs.$2;

      await Directory(downloadDir).create(recursive: true);
      await Directory(persistenceDir).create(recursive: true);

      final port = NativeEngineBridge.instance.start(
        downloadDir: downloadDir,
        persistenceDir: persistenceDir,
      );
      enginePort = port;
      _localApi = MagnetApiClient(baseUrl: 'http://127.0.0.1:$port');

      await _waitForEngineReady();
      bootState = EngineBootState.ready;
      notifyListeners();

      await refreshTasks();
      _startPolling();
    } catch (e) {
      bootState = EngineBootState.failed;
      bootError = e.toString();
      notifyListeners();
    }
  }

  Future<(String, String)> _resolveDirectories() async {
    final supportDir = await getApplicationSupportDirectory();
    final persist = p.join(supportDir.path, 'rqbit_state');
    _configFilePath = p.join(supportDir.path, 'config.json');

    final savedDownload = await _readSavedDownloadDir();
    if (savedDownload != null && savedDownload.trim().isNotEmpty) {
      return (savedDownload.trim(), persist);
    }

    if (Platform.isWindows) {
      final downloads = await getDownloadsDirectory();
      final base = downloads?.path ?? supportDir.path;
      return (p.join(base, 'JiyiBox'), persist);
    }

    if (Platform.isAndroid) {
      final extDirs = await getExternalStorageDirectories(
        type: StorageDirectory.downloads,
      );
      if (extDirs != null && extDirs.isNotEmpty) {
        return (p.join(extDirs.first.path, 'JiyiBox'), persist);
      }
      final ext = await getExternalStorageDirectory();
      final base = ext?.path ?? (await getApplicationDocumentsDirectory()).path;
      return (p.join(base, 'JiyiBox'), persist);
    }

    final docs = await getApplicationDocumentsDirectory();
    return (p.join(docs.path, 'JiyiBox'), persist);
  }

  Future<String?> _readSavedDownloadDir() async {
    try {
      final file = File(_configFilePath);
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic> && decoded['download_dir'] is String) {
        return decoded['download_dir'] as String;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _saveDownloadDir(String dirPath) async {
    if (_configFilePath.isEmpty) return;
    final file = File(_configFilePath);
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode({'download_dir': dirPath}));
  }

  Future<void> _waitForEngineReady() async {
    final api = _localApi;
    if (api == null) throw const NativeEngineException('引擎 API 未初始化');
    Object? lastErr;
    for (var i = 0; i < 20; i++) {
      try {
        final res = await api.health();
        if (res['ok'] == true) return;
      } catch (e) {
        lastErr = e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    throw NativeEngineException('等待本地引擎就绪超时：$lastErr');
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      refreshTasks(silent: true);
    });
  }

  Future<void> setDownloadDir(String newPath) async {
    final trimmed = newPath.trim();
    if (trimmed.isEmpty) return;
    await Directory(trimmed).create(recursive: true);
    downloadDir = trimmed;
    await _saveDownloadDir(trimmed);
    notifyListeners();
  }

  Future<void> refreshTasks({bool silent = false}) async {
    if (isNasMode) {
      final api = _syncNasApi();
      if (api == null) return;
      try {
        final list = await api.listTorrents();
        _nasTasks = list;
        notifyListeners();
      } catch (_) {
        if (!silent) rethrow;
      }
      return;
    }

    final api = _localApi;
    if (api == null || bootState != EngineBootState.ready) return;
    try {
      final list = await api.listTorrents();
      _localTasks = list;
      notifyListeners();
    } catch (_) {
      if (!silent) rethrow;
    }
  }

  Future<MagnetInspectResult> inspectMagnet(String rawInput) async {
    final api = _requireApi();
    final magnet = _normalizeMagnet(rawInput);
    isInspecting = true;
    notifyListeners();
    try {
      return await api.inspectMagnet(magnet);
    } finally {
      isInspecting = false;
      notifyListeners();
    }
  }

  Future<TorrentTask> startDownload({
    required String rawInput,
    List<int>? onlyFiles,
    String? customOutputFolder,
  }) async {
    final nasMode = isNasMode;
    final api = _requireApi();
    final magnet = _normalizeMagnet(rawInput);

    String? outputFolder;
    if (!nasMode) {
      final folder =
          (customOutputFolder != null && customOutputFolder.trim().isNotEmpty)
              ? customOutputFolder.trim()
              : downloadDir;
      await Directory(folder).create(recursive: true);
      outputFolder = folder;
    }

    isSubmitting = true;
    notifyListeners();
    try {
      final created = await api.addTorrent(
        magnet: magnet,
        onlyFiles: onlyFiles,
        outputFolder: outputFolder,
      );
      await refreshTasks(silent: true);
      return created;
    } finally {
      isSubmitting = false;
      notifyListeners();
    }
  }

  Future<TorrentTaskDetail> fetchDetail(int id) async {
    return _requireApi().getTorrentDetail(id);
  }

  Future<void> togglePause(TorrentTask task) async {
    final api = _requireApi();
    if (task.isPaused) {
      await api.resumeTorrent(task.id);
    } else {
      await api.pauseTorrent(task.id);
    }
    await refreshTasks(silent: true);
  }

  Future<void> reannounceTask(int id) async {
    await _requireApi().reannounceTorrent(id);
    await refreshTasks(silent: true);
  }

  Future<void> deleteTask(int id, {required bool deleteFiles}) async {
    await _requireApi().deleteTorrent(id, deleteFiles: deleteFiles);
    await refreshTasks(silent: true);
  }

  /// Batch-deletes multiple torrent tasks and returns `(succeeded, failed)`.
  Future<(int, int)> deleteTasks(
    Iterable<int> ids, {
    required bool deleteFiles,
  }) async {
    final api = _requireApi();
    var ok = 0;
    var failed = 0;
    for (final id in ids.toList()) {
      try {
        await api.deleteTorrent(id, deleteFiles: deleteFiles);
        ok++;
      } catch (_) {
        failed++;
      }
    }
    await refreshTasks(silent: true);
    return (ok, failed);
  }

  Future<(int, int)> pauseTasks(Iterable<int> ids) async {
    final api = _requireApi();
    var ok = 0;
    var failed = 0;
    for (final id in ids.toList()) {
      try {
        await api.pauseTorrent(id);
        ok++;
      } catch (_) {
        failed++;
      }
    }
    await refreshTasks(silent: true);
    return (ok, failed);
  }

  Future<(int, int)> resumeTasks(Iterable<int> ids) async {
    final api = _requireApi();
    var ok = 0;
    var failed = 0;
    for (final id in ids.toList()) {
      try {
        await api.resumeTorrent(id);
        ok++;
      } catch (_) {
        failed++;
      }
    }
    await refreshTasks(silent: true);
    return (ok, failed);
  }

  Future<void> openFolderOnDesktop(String folderPath) async {
    await LocalOpener.openFolderInOs(folderPath);
  }

  String? streamUrlForFile(int torrentId, int fileId) {
    if (isNasMode) {
      return _syncNasApi()?.buildTorrentStreamUrl(torrentId, fileId);
    }
    if (bootState != EngineBootState.ready) return null;
    return _localApi?.buildTorrentStreamUrl(torrentId, fileId);
  }

  MagnetApiClient _requireApi() {
    if (isNasMode) {
      final nasApi = _syncNasApi();
      if (nasApi == null) {
        throw const EngineApiException('NAS 服务端未连接，请先在「NAS 空间」登录');
      }
      return nasApi;
    }
    final api = _localApi;
    if (api == null || bootState != EngineBootState.ready) {
      throw const EngineApiException('本地磁力引擎尚未就绪');
    }
    return api;
  }

  String _normalizeMagnet(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const EngineApiException('请输入磁力链接');
    }
    final lower = trimmed.toLowerCase();
    // Allow noisy text containing magnet:?, thunder:// wrappers, ed2k (handled with clear server hint), or bare InfoHash
    if (lower.contains('magnet:?') ||
        lower.contains('thunder://') ||
        lower.contains('ed2k://')) {
      return trimmed;
    }
    final compact = trimmed.replaceAll(RegExp(r'\s+'), '');
    final hex40 = RegExp(r'^[a-fA-F0-9]{40}$');
    final base32 = RegExp(r'^[a-zA-Z2-7]{32}$');
    if (hex40.hasMatch(compact) || base32.hasMatch(compact)) {
      return 'magnet:?xt=urn:btih:$compact';
    }
    throw const EngineApiException(
      '请输入有效的磁力链接（包含 magnet:?、thunder://，或 40/32 位 InfoHash）',
    );
  }

  @override
  void dispose() {
    nasController?.removeListener(_handleNasChanged);
    _pollTimer?.cancel();
    super.dispose();
  }
}

class TorrentFileInfo {
  final int id;
  final String name;
  final String path;
  final int length;
  final bool included;
  final int progressBytes;

  const TorrentFileInfo({
    required this.id,
    required this.name,
    required this.path,
    required this.length,
    this.included = true,
    this.progressBytes = 0,
  });

  double get progress => length > 0 ? (progressBytes / length).clamp(0.0, 1.0) : 0.0;

  factory TorrentFileInfo.fromJson(Map<String, dynamic> json) {
    return TorrentFileInfo(
      id: (json['id'] as num).toInt(),
      name: (json['name'] ?? '') as String,
      path: (json['path'] ?? json['name'] ?? '') as String,
      length: (json['length'] as num? ?? 0).toInt(),
      included: (json['included'] as bool?) ?? true,
      progressBytes: (json['progress_bytes'] as num? ?? 0).toInt(),
    );
  }
}

class MagnetInspectResult {
  final String magnet;
  final String infoHash;
  final String name;
  final int totalBytes;
  final List<TorrentFileInfo> files;

  const MagnetInspectResult({
    required this.magnet,
    required this.infoHash,
    required this.name,
    required this.totalBytes,
    required this.files,
  });

  factory MagnetInspectResult.fromJson(String magnet, Map<String, dynamic> json) {
    final rawFiles = (json['files'] as List<dynamic>? ?? const []);
    return MagnetInspectResult(
      magnet: magnet,
      infoHash: (json['info_hash'] ?? '') as String,
      name: (json['name'] ?? '未命名资源') as String,
      totalBytes: (json['total_bytes'] as num? ?? 0).toInt(),
      files: rawFiles
          .map((e) => TorrentFileInfo.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class TorrentTask {
  final int id;
  final String infoHash;
  final String name;
  final String state;
  final bool finished;
  final String outputFolder;
  final int totalBytes;
  final int progressBytes;
  final int uploadedBytes;
  final double downloadSpeedBps;
  final double uploadSpeedBps;
  final int peersLive;
  final int peersSeen;
  final int peersConnecting;
  final int peersQueued;
  final int peersDead;
  final int peersNotNeeded;
  final int peersLiveTcp;
  final int peersLiveUtp;
  final int peersLiveSeeders;
  final bool isPrivate;
  final int fileCount;
  final String? error;

  const TorrentTask({
    required this.id,
    required this.infoHash,
    required this.name,
    required this.state,
    required this.finished,
    required this.outputFolder,
    required this.totalBytes,
    required this.progressBytes,
    required this.uploadedBytes,
    required this.downloadSpeedBps,
    required this.uploadSpeedBps,
    required this.peersLive,
    required this.peersSeen,
    this.peersConnecting = 0,
    this.peersQueued = 0,
    this.peersDead = 0,
    this.peersNotNeeded = 0,
    this.peersLiveTcp = 0,
    this.peersLiveUtp = 0,
    this.peersLiveSeeders = 0,
    this.isPrivate = false,
    required this.fileCount,
    this.error,
  });

  double get progress =>
      totalBytes > 0 ? (progressBytes / totalBytes).clamp(0.0, 1.0) : (finished ? 1.0 : 0.0);

  bool get isPaused => state == 'paused';
  bool get isError => state == 'error' || (error != null && error!.isNotEmpty);
  bool get isLive => state == 'live';
  bool get isInitializing => state == 'initializing';

  /// Returns an actionable Chinese diagnostic hint when an active torrent has 0 live peers.
  String? get stallDiagnosticHint {
    if (finished || isPaused || isError || peersLive > 0) return null;
    if (isPrivate) {
      return '私有 PT 种子（已按协议禁用 DHT 与公共 Tracker），缺少原站 Passkey 无法公网下载';
    }
    if (peersConnecting > 0) {
      return '正在通过 TCP + uTP 连接 $peersConnecting 个节点（已发现 $peersSeen 个）…';
    }
    if (peersNotNeeded > 0 && peersDead == 0) {
      return '已连上的 $peersNotNeeded 个节点均无可用分片（当前均为 0% 下载者，暂无做种源）';
    }
    if (peersDead > 0 && peersNotNeeded > 0) {
      return '不可达 $peersDead 个 · 无可用分片 $peersNotNeeded 个（可点详情「重新搜源」或换 Wi-Fi/NAS）';
    }
    if (peersDead > 0) {
      return '已尝试 $peersDead 个节点均不可达（对方已离线或 NAT 阻断，可点详情「重新搜源」或换网络）';
    }
    if (peersSeen == 0) {
      return '正在通过 DHT 与公共 Tracker 寻找做种节点…';
    }
    return null;
  }

  factory TorrentTask.fromJson(Map<String, dynamic> json) {
    return TorrentTask(
      id: (json['id'] as num).toInt(),
      infoHash: (json['info_hash'] ?? '') as String,
      name: (json['name'] ?? '未命名任务') as String,
      state: (json['state'] ?? 'unknown') as String,
      finished: (json['finished'] as bool?) ?? false,
      outputFolder: (json['output_folder'] ?? '') as String,
      totalBytes: (json['total_bytes'] as num? ?? 0).toInt(),
      progressBytes: (json['progress_bytes'] as num? ?? 0).toInt(),
      uploadedBytes: (json['uploaded_bytes'] as num? ?? 0).toInt(),
      downloadSpeedBps: (json['download_speed_bps'] as num? ?? 0).toDouble(),
      uploadSpeedBps: (json['upload_speed_bps'] as num? ?? 0).toDouble(),
      peersLive: (json['peers_live'] as num? ?? 0).toInt(),
      peersSeen: (json['peers_seen'] as num? ?? 0).toInt(),
      peersConnecting: (json['peers_connecting'] as num? ?? 0).toInt(),
      peersQueued: (json['peers_queued'] as num? ?? 0).toInt(),
      peersDead: (json['peers_dead'] as num? ?? 0).toInt(),
      peersNotNeeded: (json['peers_not_needed'] as num? ?? 0).toInt(),
      peersLiveTcp: (json['peers_live_tcp'] as num? ?? 0).toInt(),
      peersLiveUtp: (json['peers_live_utp'] as num? ?? 0).toInt(),
      peersLiveSeeders: (json['peers_live_seeders'] as num? ?? 0).toInt(),
      isPrivate: (json['is_private'] as bool?) ?? false,
      fileCount: (json['file_count'] as num? ?? 0).toInt(),
      error: json['error'] as String?,
    );
  }
}

class TorrentTaskDetail {
  final TorrentTask task;
  final List<TorrentFileInfo> files;

  const TorrentTaskDetail({
    required this.task,
    required this.files,
  });

  factory TorrentTaskDetail.fromJson(Map<String, dynamic> json) {
    final rawFiles = (json['files'] as List<dynamic>? ?? const []);
    return TorrentTaskDetail(
      task: TorrentTask.fromJson(json),
      files: rawFiles
          .map((e) => TorrentFileInfo.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

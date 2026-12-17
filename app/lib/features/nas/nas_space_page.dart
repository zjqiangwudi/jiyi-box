import 'dart:io';

import 'package:file_selector_windows/file_selector_windows.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/models/nas_models.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/local_opener.dart';
import '../circle/create_share_dialog.dart';
import '../preview/image_viewer_page.dart';
import '../preview/media_player_page.dart';
import '../preview/text_viewer_page.dart';
import 'nas_controller.dart';
import 'nas_transfer_dialog.dart';
import 'widgets/nas_browser_header.dart';
import 'widgets/nas_entry_card.dart';
import 'widgets/nas_login_view.dart';

class NasSpacePage extends StatefulWidget {
  const NasSpacePage({
    super.key,
    required this.controller,
    required this.localDownloadRoot,
    this.initialPath,
    this.onNavigateReset,
    this.onOpenLocalFolder,
    this.onOpenCircleTab,
  });

  final NasController controller;
  final String localDownloadRoot;
  final String? initialPath;
  final VoidCallback? onNavigateReset;
  final ValueChanged<String>? onOpenLocalFolder;
  final VoidCallback? onOpenCircleTab;

  @override
  State<NasSpacePage> createState() => _NasSpacePageState();
}

class _NasSpacePageState extends State<NasSpacePage> {
  String _currentPath = '';
  List<NasEntry> _entries = const [];
  bool _loading = false;
  String? _browserError;

  bool _selectionMode = false;
  final Set<String> _selectedRelPaths = <String>{};
  bool _batchDeleting = false;

  bool _wasConnected = false;

  NasController get _ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    _currentPath = widget.initialPath?.trim() ?? '';
    _wasConnected = _ctrl.isConnected;
    _ctrl.addListener(_onControllerChanged);
    if (_ctrl.isConnected) {
      _loadDirectory();
    }
  }

  @override
  void didUpdateWidget(covariant NasSpacePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialPath != null &&
        widget.initialPath != oldWidget.initialPath &&
        _ctrl.isConnected) {
      _exitSelectionMode();
      _currentPath = widget.initialPath!.trim();
      _loadDirectory();
    }
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final nowConnected = _ctrl.isConnected;
    if (nowConnected && !_wasConnected) {
      _wasConnected = true;
      _loadDirectory();
    } else if (!nowConnected && _wasConnected) {
      _wasConnected = false;
      setState(() {
        _entries = const [];
        _currentPath = '';
        _exitSelectionMode();
      });
    }
  }

  void _showToast(String message, {bool isError = false, SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Theme.of(context).colorScheme.error : null,
        action: action,
      ),
    );
  }

  Future<void> _confirmDisconnect() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('退出 NAS 登录'),
        content: Text('确定要退出当前账号「${_ctrl.displayAccountName}」并断开 NAS 连接吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _ctrl.disconnectAndClear();
    if (!mounted) return;
    _showToast('已退出 NAS 登录');
  }

  Future<void> _loadDirectory() async {
    final api = _ctrl.api;
    if (api == null) return;
    setState(() {
      _loading = true;
      _browserError = null;
    });

    try {
      final result = await api.listFiles(_currentPath);
      if (!mounted) return;
      final validPaths = result.entries.map((e) => e.relPath).toSet();
      setState(() {
        _currentPath = result.currentPath;
        _entries = result.entries;
        _selectedRelPaths.removeWhere((p) => !validPaths.contains(p));
        if (_deletableEntries.isEmpty) _exitSelectionMode();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _browserError = e.toString();
        _loading = false;
      });
    }
  }

  List<NasEntry> get _deletableEntries =>
      _entries.where((e) => !e.protected).toList();

  void _enterSelectionMode([String? initialRelPath]) {
    setState(() {
      _selectionMode = true;
      if (initialRelPath != null) {
        _selectedRelPaths.add(initialRelPath);
      }
    });
  }

  void _exitSelectionMode() {
    _selectionMode = false;
    _selectedRelPaths.clear();
  }

  void _toggleSelect(String relPath) {
    setState(() {
      if (!_selectedRelPaths.remove(relPath)) {
        _selectedRelPaths.add(relPath);
      }
    });
  }

  void _toggleSelectAll() {
    final deletable = _deletableEntries.map((e) => e.relPath).toSet();
    final allSelected =
        deletable.isNotEmpty && deletable.every(_selectedRelPaths.contains);
    setState(() {
      if (allSelected) {
        _selectedRelPaths.clear();
      } else {
        _selectedRelPaths
          ..clear()
          ..addAll(deletable);
      }
    });
  }

  void _enterPath(String relPath) {
    setState(() {
      _exitSelectionMode();
      _currentPath = relPath;
    });
    _loadDirectory();
  }

  void _goUp() {
    if (_currentPath.isEmpty) return;
    final idx = _currentPath.lastIndexOf('/');
    final parent = idx < 0 ? '' : _currentPath.substring(0, idx);
    _enterPath(parent);
  }

  void _goRoot() {
    widget.onNavigateReset?.call();
    _enterPath('');
  }

  Future<void> _sharePaths(List<String> paths, {String? suggestedTitle}) async {
    final api = _ctrl.api;
    if (api == null || paths.isEmpty) return;
    final created = await showCreateShareDialog(
      context,
      api: api,
      paths: paths,
      suggestedTitle: suggestedTitle,
      onOpenCircleTab: widget.onOpenCircleTab,
    );
    if (created != null && mounted && _selectionMode) {
      setState(_exitSelectionMode);
    }
  }

  Future<void> _handleUpload(NasUploadKind kind) async {
    final api = _ctrl.api;
    if (api == null) return;

    List<String> pickedPaths = const [];
    try {
      if (Platform.isWindows) {
        if (kind == NasUploadKind.folder) {
          final dir = await FileSelectorWindows().getDirectoryPath(
            confirmButtonText: '上传整个文件夹',
          );
          if (dir != null && dir.trim().isNotEmpty) {
            pickedPaths = [dir.trim()];
          }
        } else {
          final files = await FileSelectorWindows().openFiles(
            confirmButtonText:
                kind == NasUploadKind.media ? '上传图片 / 视频' : '上传本地文件',
          );
          pickedPaths = files.map((f) => f.path).where((p) => p.isNotEmpty).toList();
        }
      } else if (Platform.isAndroid) {
        pickedPaths = await LocalOpener.pickFilesOnAndroid(
          mediaOnly: kind == NasUploadKind.media,
        );
      }
    } catch (e) {
      _showToast('选择本地文件失败：$e', isError: true);
      return;
    }

    if (pickedPaths.isEmpty || !mounted) return;
    // Default upload target is the user's private (non-public) space when at root.
    final targetDir = _currentPath.isEmpty ? 'private' : _currentPath;
    final isTargetPrivate =
        targetDir == 'private' || targetDir.startsWith('private/');
    final result = await showNasUploadDialog(
      context,
      api: api,
      localPaths: pickedPaths,
      targetDir: targetDir,
      cleanupLocalFilesAfter: Platform.isAndroid,
    );
    if (result == null || !mounted) return;

    if (result.cancelled) {
      _showToast(
        result.succeeded > 0
            ? '已取消剩余上传（已完成 ${result.succeeded} 个文件）'
            : '上传已取消',
      );
    } else if (result.failed == 0) {
      _showToast(
        isTargetPrivate
            ? '已上传 ${result.succeeded} 个文件到我的私密空间（默认不公开，仅自己可见）'
            : '已上传 ${result.succeeded} 个文件到 NAS（$targetDir）',
      );
    } else {
      _showToast(
        '上传完成：成功 ${result.succeeded} 个，失败 ${result.failed} 个',
        isError: true,
      );
    }
    if (_currentPath.isEmpty && result.succeeded > 0) {
      _enterPath('private');
    } else {
      await _loadDirectory();
    }
  }

  Future<void> _handleCreateFolder() async {
    final api = _ctrl.api;
    if (api == null || _currentPath.isEmpty) return;

    final nameCtrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('新建 NAS 文件夹'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: '文件夹名称',
            hintText: '创建于 $_currentPath/',
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(nameCtrl.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    if (name == null || name.isEmpty) return;

    try {
      await api.createFolder('$_currentPath/$name');
      _showToast('已创建文件夹：$name');
      await _loadDirectory();
    } catch (e) {
      _showToast(e.toString(), isError: true);
    }
  }

  Future<void> _openEntry(NasEntry entry) async {
    if (entry.isDir) {
      _enterPath(entry.relPath);
      return;
    }
    final api = _ctrl.api;
    if (api == null) return;

    final kind = classifyFileName(entry.name);
    if (kind == LocalFileKind.image) {
      final siblingImages = _entries
          .where((e) => !e.isDir && classifyFileName(e.name) == LocalFileKind.image)
          .toList();
      final idx = siblingImages.indexWhere((e) => e.relPath == entry.relPath);
      final urls = siblingImages.map((e) => api.buildStreamUrl(e.relPath)).toList();
      final titles = siblingImages.map((e) => e.name).toList();
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => ImageViewerPage(
            imagePaths: urls,
            titles: titles,
            initialIndex: idx < 0 ? 0 : idx,
          ),
        ),
      );
      return;
    }

    if (kind == LocalFileKind.text) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => TextViewerPage(
            displayTitle: entry.name,
            remoteLoader: (offset, limit) => api.readTextChunk(
              entry.relPath,
              offset: offset,
              limit: limit,
            ),
          ),
        ),
      );
      return;
    }

    if (kind == LocalFileKind.video || kind == LocalFileKind.audio) {
      final isAudio = kind == LocalFileKind.audio;
      final mediaItems = <MediaSourceItem>[];
      final externalSubs = <ExternalSubtitleOption>[];
      var initialIndex = 0;

      for (final item in _entries) {
        if (item.isDir) continue;
        if (isSubtitleFileName(item.name)) {
          externalSubs.add(
            ExternalSubtitleOption(
              label: item.name,
              uri: api.buildStreamUrl(item.relPath),
            ),
          );
          continue;
        }
        final k = classifyFileName(item.name);
        if ((isAudio && k == LocalFileKind.audio) ||
            (!isAudio && k == LocalFileKind.video)) {
          if (item.relPath == entry.relPath) {
            initialIndex = mediaItems.length;
          }
          mediaItems.add(
            MediaSourceItem(
              title: item.name,
              uri: api.buildStreamUrl(item.relPath),
              isAudio: isAudio,
              isStreaming: true,
              sourceLabel: 'NAS 在线',
            ),
          );
        }
      }

      if (mediaItems.isNotEmpty) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => MediaPlayerPage(
              items: mediaItems,
              initialIndex: initialIndex,
              externalSubtitles: externalSubs,
            ),
          ),
        );
      }
      return;
    }

    await _downloadEntryToLocal(entry);
  }

  Future<void> _downloadEntryToLocal(NasEntry entry) async {
    final api = _ctrl.api;
    if (api == null || entry.isDir) return;
    if (widget.localDownloadRoot.isEmpty) {
      _showToast('本地下载目录尚未就绪', isError: true);
      return;
    }

    final result = await showNasDownloadDialog(
      context,
      api: api,
      entry: entry,
      localDownloadRoot: widget.localDownloadRoot,
    );
    if (result == null || !mounted) return;
    if (result.cancelled) {
      _showToast('已取消下载');
    } else if (result.error != null) {
      _showToast(result.error!, isError: true);
    } else if (result.savedPath != null) {
      final savedDir = p.dirname(result.savedPath!);
      _showToast(
        '已保存到本地：${p.basename(result.savedPath!)}',
        action: widget.onOpenLocalFolder != null
            ? SnackBarAction(
                label: '查看文件',
                onPressed: () => widget.onOpenLocalFolder!(savedDir),
              )
            : null,
      );
    }
  }

  Future<void> _confirmDeleteSingle(NasEntry entry) async {
    final api = _ctrl.api;
    if (api == null || entry.protected) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(entry.isDir ? '删除 NAS 文件夹' : '删除 NAS 文件'),
        content: Text(
          entry.isDir
              ? '确定要从 NAS 彻底删除文件夹「${entry.name}」及其中的全部内容（${formatBytes(entry.sizeBytes)}）吗？此操作不可恢复。'
              : '确定要从 NAS 彻底删除文件「${entry.name}」（${formatBytes(entry.sizeBytes)}）吗？此操作不可恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final (ok, failed) = await api.deletePaths([entry.relPath]);
      _showToast(
        failed == 0 ? '已删除：${entry.name}' : '删除失败（成功 $ok，失败 $failed）',
        isError: failed > 0,
      );
      await _loadDirectory();
    } catch (e) {
      _showToast(e.toString(), isError: true);
    }
  }

  Future<void> _confirmBatchDelete() async {
    final api = _ctrl.api;
    if (api == null) return;
    final targets = _deletableEntries
        .where((e) => _selectedRelPaths.contains(e.relPath))
        .toList();
    if (targets.isEmpty) return;

    final totalBytes = targets.fold<int>(0, (s, e) => s + e.sizeBytes);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('批量删除 ${targets.length} 个 NAS 项目'),
        content: Text(
          '确定要从 NAS 彻底删除所选的 ${targets.length} 个项目（共约 ${formatBytes(totalBytes)}）吗？此操作不可恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text('彻底删除 (${targets.length})'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _batchDeleting = true);
    try {
      final (ok, failed) =
          await api.deletePaths(targets.map((e) => e.relPath).toList());
      if (!mounted) return;
      setState(() {
        _batchDeleting = false;
        _exitSelectionMode();
      });
      _showToast(
        failed == 0 ? '已批量删除 $ok 项' : '已删除 $ok 项，$failed 项失败',
        isError: failed > 0,
      );
      await _loadDirectory();
    } catch (e) {
      if (mounted) setState(() => _batchDeleting = false);
      _showToast(e.toString(), isError: true);
    }
  }

  List<(String, String)> _buildBreadcrumbs() {
    final crumbs = <(String, String)>[('NAS 空间', '')];
    if (_currentPath.isEmpty) return crumbs;
    final parts = _currentPath.split('/');
    var acc = '';
    for (final seg in parts) {
      acc = acc.isEmpty ? seg : '$acc/$seg';
      final label = switch (acc) {
        'private' => '我的私密文件 (不公开)',
        'downloads' => '离线下载 (downloads)',
        'uploads' => '公共共享区 (uploads)',
        _ => seg,
      };
      crumbs.add((label, acc));
    }
    return crumbs;
  }

  Widget _buildBrowserView(BuildContext context) {
    final theme = Theme.of(context);
    final crumbs = _buildBreadcrumbs();
    final deletable = _deletableEntries;
    final selectedEntries =
        deletable.where((e) => _selectedRelPaths.contains(e.relPath)).toList();
    final selectedBytes =
        selectedEntries.fold<int>(0, (s, e) => s + e.sizeBytes);
    final allSelected =
        deletable.isNotEmpty && selectedEntries.length == deletable.length;

    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) {
          setState(_exitSelectionMode);
        }
      },
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                NasAccountHeaderCard(
                  controller: _ctrl,
                  currentPath: _currentPath,
                  onUpload: _handleUpload,
                  onDisconnect: _confirmDisconnect,
                ),
                if (_currentPath == 'private' || _currentPath.startsWith('private/')) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.deepPurple.shade600.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Colors.deepPurple.shade600.withValues(alpha: 0.22),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.lock_outline_rounded,
                          size: 16,
                          color: Colors.deepPurple.shade700,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '私密空间中的文件默认不公开，仅你自己可见（含管理员在内均无法查看）；需要给好友看时，点击文件右侧分享图标即可按需分享。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: Colors.deepPurple.shade800,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                if (_selectionMode)
                  NasSelectionActionBar(
                    selectedCount: selectedEntries.length,
                    totalCount: deletable.length,
                    selectedBytes: selectedBytes,
                    allSelected: allSelected,
                    busy: _batchDeleting,
                    onCancel: () => setState(_exitSelectionMode),
                    onToggleSelectAll: _toggleSelectAll,
                    onShareSelected: () => _sharePaths(
                      selectedEntries.map((e) => e.relPath).toList(),
                      suggestedTitle: selectedEntries.length == 1
                          ? selectedEntries.first.name
                          : '${selectedEntries.first.name} 等 ${selectedEntries.length} 项',
                    ),
                    onDeleteSelected: _confirmBatchDelete,
                  )
                else
                  NasBreadcrumbBar(
                    currentPath: _currentPath,
                    crumbs: crumbs,
                    hasDeletableEntries: deletable.isNotEmpty,
                    onGoUp: _goUp,
                    onGoRoot: _goRoot,
                    onSelectPath: _enterPath,
                    onCreateFolder: _handleCreateFolder,
                    onEnterSelectionMode: () => _enterSelectionMode(),
                    onRefresh: _loadDirectory,
                  ),
                const SizedBox(height: 10),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _browserError != null
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _browserError!,
                                    style: TextStyle(color: theme.colorScheme.error),
                                  ),
                                  const SizedBox(height: 8),
                                  OutlinedButton(
                                    onPressed: _loadDirectory,
                                    child: const Text('重试'),
                                  ),
                                ],
                              ),
                            )
                          : _entries.isEmpty
                              ? Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.cloud_outlined,
                                        size: 52,
                                        color: theme.colorScheme.outline,
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        '当前 NAS 目录为空',
                                        style: theme.textTheme.bodyMedium?.copyWith(
                                          color: theme.colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        _currentPath == 'private' ||
                                                _currentPath.startsWith('private/')
                                            ? '点击上方「上传本地文件」备份图片、视频或文档，默认仅自己可见'
                                            : '可点击上方「上传本地文件」（默认存至私密空间），或在「磁力任务」切换为 NAS 离线下载',
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: theme.colorScheme.outline,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : RefreshIndicator(
                                  onRefresh: _loadDirectory,
                                  child: ListView.separated(
                                    itemCount: _entries.length,
                                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                                    itemBuilder: (context, index) {
                                      final entry = _entries[index];
                                      final selectable = !entry.protected;
                                      final isSelected =
                                          _selectedRelPaths.contains(entry.relPath);
                                      return NasEntryCard(
                                        entry: entry,
                                        selectionMode: _selectionMode && selectable,
                                        selected: isSelected,
                                        onTap: _selectionMode
                                            ? (selectable
                                                ? () => _toggleSelect(entry.relPath)
                                                : () {})
                                            : () => _openEntry(entry),
                                        onLongPress: (!_selectionMode && selectable)
                                            ? () => _enterSelectionMode(entry.relPath)
                                            : null,
                                        onShare: selectable
                                            ? () => _sharePaths(
                                                  [entry.relPath],
                                                  suggestedTitle: entry.name,
                                                )
                                            : null,
                                        onDownload: () => _downloadEntryToLocal(entry),
                                        onCopyUrl: () {
                                          final url = _ctrl.api?.buildStreamUrl(entry.relPath);
                                          if (url != null) {
                                            Clipboard.setData(ClipboardData(text: url));
                                            _showToast('已复制 NAS 流地址');
                                          }
                                        },
                                        onDelete: () => _confirmDeleteSingle(entry),
                                      );
                                    },
                                  ),
                                ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _ctrl,
      builder: (context, _) {
        return _ctrl.isConnected
            ? _buildBrowserView(context)
            : NasLoginView(
                controller: _ctrl,
                onShowToast: (msg, {bool isError = false}) =>
                    _showToast(msg, isError: isError),
              );
      },
    );
  }
}

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/utils/formatters.dart';
import '../../core/utils/local_opener.dart';
import '../circle/create_share_dialog.dart';
import '../nas/nas_controller.dart';
import '../nas/nas_transfer_dialog.dart';
import '../preview/file_preview_helper.dart';
import 'widgets/local_file_entry_card.dart';
import 'widgets/local_files_header.dart';
import 'widgets/local_fs_entry.dart';

class LocalFilesPage extends StatefulWidget {
  const LocalFilesPage({
    super.key,
    required this.rootDir,
    this.initialDir,
    this.onNavigateReset,
    this.nasController,
    this.onOpenNasSpace,
    this.onOpenCircleTab,
  });

  final String rootDir;
  final String? initialDir;
  final VoidCallback? onNavigateReset;
  final NasController? nasController;
  final VoidCallback? onOpenNasSpace;
  final VoidCallback? onOpenCircleTab;

  @override
  State<LocalFilesPage> createState() => _LocalFilesPageState();
}

class _LocalFilesPageState extends State<LocalFilesPage> {
  late String _currentDir;
  List<LocalFsEntry> _entries = const [];
  bool _loading = true;
  String? _error;
  LocalFileSortMode _sortMode = LocalFileSortMode.modifiedDesc;

  bool _selectionMode = false;
  final Set<String> _selectedPaths = <String>{};
  bool _batchDeleting = false;

  @override
  void initState() {
    super.initState();
    _currentDir = _pickInitialDir();
    _loadEntries();
  }

  @override
  void didUpdateWidget(covariant LocalFilesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialDir != null &&
        widget.initialDir!.isNotEmpty &&
        widget.initialDir != oldWidget.initialDir) {
      _exitSelectionMode();
      _currentDir = widget.initialDir!;
      _loadEntries();
    } else if (widget.rootDir != oldWidget.rootDir && _currentDir.isEmpty) {
      _exitSelectionMode();
      _currentDir = widget.rootDir;
      _loadEntries();
    }
  }

  String _pickInitialDir() {
    if (widget.initialDir != null && widget.initialDir!.trim().isNotEmpty) {
      return widget.initialDir!.trim();
    }
    return widget.rootDir;
  }

  void _enterSelectionMode([String? initialPath]) {
    setState(() {
      _selectionMode = true;
      if (initialPath != null) {
        _selectedPaths.add(initialPath);
      }
    });
  }

  void _exitSelectionMode() {
    _selectionMode = false;
    _selectedPaths.clear();
  }

  void _toggleSelectPath(String path) {
    setState(() {
      if (!_selectedPaths.remove(path)) {
        _selectedPaths.add(path);
      }
    });
  }

  void _toggleSelectAll() {
    final allPaths = _entries.map((e) => e.entity.path).toSet();
    final allSelected =
        allPaths.isNotEmpty && allPaths.every(_selectedPaths.contains);
    setState(() {
      if (allSelected) {
        _selectedPaths.clear();
      } else {
        _selectedPaths
          ..clear()
          ..addAll(allPaths);
      }
    });
  }

  Future<void> _loadEntries() async {
    if (_currentDir.trim().isEmpty) {
      setState(() {
        _entries = const [];
        _loading = false;
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final dir = Directory(_currentDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }

      final raw = await dir.list(followLinks: false).toList();
      final result = <LocalFsEntry>[];

      for (final entity in raw) {
        final name = p.basename(entity.path);
        if (name.startsWith('.')) continue;
        try {
          final stat = await entity.stat();
          final isDir = stat.type == FileSystemEntityType.directory;
          var size = stat.size;
          var childCount = 0;
          if (isDir) {
            final summary = await summarizeLocalFolder(Directory(entity.path));
            childCount = summary.$1;
            size = summary.$2;
          }
          result.add(
            LocalFsEntry(
              entity: entity,
              name: name,
              isDir: isDir,
              sizeBytes: size,
              childCount: childCount,
              modified: stat.modified,
            ),
          );
        } catch (_) {}
      }

      sortLocalFsEntries(result, _sortMode);
      final validPaths = result.map((e) => e.entity.path).toSet();
      if (!mounted) return;
      setState(() {
        _entries = result;
        _selectedPaths.removeWhere((p) => !validPaths.contains(p));
        if (_entries.isEmpty) _exitSelectionMode();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '读取目录失败：$e';
        _loading = false;
      });
    }
  }

  bool get _canGoUp {
    if (_currentDir.isEmpty || widget.rootDir.isEmpty) return false;
    final normCurrent = p.normalize(_currentDir).toLowerCase();
    final normRoot = p.normalize(widget.rootDir).toLowerCase();
    if (normCurrent == normRoot) return false;
    return p.dirname(_currentDir) != _currentDir;
  }

  void _goUp() {
    if (!_canGoUp) return;
    final parent = p.dirname(_currentDir);
    setState(() {
      _exitSelectionMode();
      _currentDir = parent;
    });
    _loadEntries();
  }

  void _goToRoot() {
    if (widget.rootDir.isEmpty) return;
    setState(() {
      _exitSelectionMode();
      _currentDir = widget.rootDir;
    });
    widget.onNavigateReset?.call();
    _loadEntries();
  }

  void _enterFolder(String folderPath) {
    setState(() {
      _exitSelectionMode();
      _currentDir = folderPath;
    });
    _loadEntries();
  }

  Future<void> _openEntry(LocalFsEntry entry) async {
    if (entry.isDir) {
      _enterFolder(entry.entity.path);
      return;
    }
    final siblingFiles = _entries
        .where((e) => !e.isDir)
        .map((e) => e.entity.path)
        .toList();
    await openLocalFileSmart(
      context,
      entry.entity.path,
      siblingFiles: siblingFiles,
    );
  }

  Future<void> _openWithSystem(LocalFsEntry entry) async {
    try {
      if (entry.isDir) {
        final opened = await LocalOpener.openFolderInOs(entry.entity.path);
        if (!opened && mounted) {
          _enterFolder(entry.entity.path);
        }
      } else {
        await LocalOpener.openFileWithSystem(entry.entity.path);
      }
    } catch (e) {
      _showToast(e.toString(), isError: true);
    }
  }

  Future<void> _deleteEntry(LocalFsEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(entry.isDir ? '删除本地文件夹' : '删除本地文件'),
        content: Text(
          entry.isDir
              ? '确定要彻底删除文件夹「${entry.name}」及其中的全部内容（${formatBytes(entry.sizeBytes)}）吗？此操作不可恢复。'
              : '确定要彻底删除文件「${entry.name}」（${formatBytes(entry.sizeBytes)}）吗？此操作不可恢复。',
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
      await entry.entity.delete(recursive: true);
      _showToast('已删除：${entry.name}');
      await _loadEntries();
    } catch (e) {
      _showToast('删除失败：$e', isError: true);
    }
  }

  Future<void> _confirmBatchDelete() async {
    final targets =
        _entries.where((e) => _selectedPaths.contains(e.entity.path)).toList();
    if (targets.isEmpty) return;

    final folderCount = targets.where((e) => e.isDir).length;
    final fileCount = targets.length - folderCount;
    final totalBytes = targets.fold<int>(0, (sum, e) => sum + e.sizeBytes);

    final parts = <String>[
      if (folderCount > 0) '$folderCount 个文件夹',
      if (fileCount > 0) '$fileCount 个文件',
    ];

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('批量删除 ${targets.length} 项'),
        content: Text(
          '确定要彻底删除所选的 ${parts.join('和 ')}（共约 ${formatBytes(totalBytes)}）吗？此操作不可恢复。',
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
    var ok = 0;
    var failed = 0;
    for (final item in targets) {
      try {
        if (await item.entity.exists()) {
          await item.entity.delete(recursive: true);
        }
        ok++;
      } catch (_) {
        failed++;
      }
    }

    if (!mounted) return;
    setState(() {
      _batchDeleting = false;
      _exitSelectionMode();
    });
    _showToast(
      failed == 0
          ? '已删除 $ok 项，释放约 ${formatBytes(totalBytes)}'
          : '已删除 $ok 项，$failed 项删除失败（可能正被占用）',
      isError: failed > 0,
    );
    await _loadEntries();
  }

  Future<void> _uploadPathsToNas(List<String> localPaths) async {
    final api = widget.nasController?.api;
    if (api == null) {
      _showToast('请先在「NAS 空间」登录 NAS 服务端', isError: true);
      return;
    }
    final result = await showNasUploadDialog(
      context,
      api: api,
      localPaths: localPaths,
      targetDir: 'private',
    );
    if (result == null || !mounted) return;

    if (result.succeeded > 0 && _selectionMode) {
      setState(_exitSelectionMode);
    }

    if (result.cancelled) {
      _showToast(
        result.succeeded > 0
            ? '已取消剩余上传（已完成 ${result.succeeded} 个文件）'
            : '上传已取消',
      );
      return;
    }

    final action = widget.onOpenNasSpace != null && result.succeeded > 0
        ? SnackBarAction(
            label: '查看私密空间',
            onPressed: widget.onOpenNasSpace!,
          )
        : null;
    if (result.failed == 0) {
      _showToast('已上传 ${result.succeeded} 个文件到我的私密空间（不公开）', action: action);
    } else {
      _showToast(
        '上传完成：成功 ${result.succeeded} 个，失败 ${result.failed} 个',
        isError: true,
        action: action,
      );
    }
  }

  Future<void> _uploadAndShareToCircle(LocalFsEntry entry) async {
    final api = widget.nasController?.api;
    if (api == null) {
      _showToast('请先在「NAS 空间」登录 NAS 服务端', isError: true);
      return;
    }
    final ts = DateTime.now().millisecondsSinceEpoch;
    final targetDir = 'private/分享/$ts';
    final result = await showNasUploadDialog(
      context,
      api: api,
      localPaths: [entry.entity.path],
      targetDir: targetDir,
    );
    if (result == null || !mounted || result.cancelled) return;
    if (result.uploadedRelPaths.isEmpty) {
      _showToast(result.lastError ?? '上传失败，无法创建分享', isError: true);
      return;
    }
    final sharePaths = entry.isDir ? ['$targetDir/${entry.name}'] : result.uploadedRelPaths;
    await showCreateShareDialog(
      context,
      api: api,
      paths: sharePaths,
      suggestedTitle: entry.name,
      onOpenCircleTab: widget.onOpenCircleTab,
    );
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

  List<(String, String)> _buildBreadcrumbs() {
    if (_currentDir.isEmpty) return const [];
    final normRoot = widget.rootDir.isEmpty ? '' : p.normalize(widget.rootDir);
    final normCurrent = p.normalize(_currentDir);

    if (normRoot.isNotEmpty && p.isWithin(normRoot, normCurrent)) {
      final rel = p.relative(normCurrent, from: normRoot);
      final parts = p.split(rel);
      final crumbs = <(String, String)>[(p.basename(normRoot), normRoot)];
      var acc = normRoot;
      for (final part in parts) {
        acc = p.join(acc, part);
        crumbs.add((part, acc));
      }
      return crumbs;
    }

    return [(p.basename(normCurrent).isEmpty ? normCurrent : p.basename(normCurrent), normCurrent)];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final crumbs = _buildBreadcrumbs();
    final totalFolders = _entries.where((e) => e.isDir).length;
    final totalFiles = _entries.length - totalFolders;

    final selectedEntries =
        _entries.where((e) => _selectedPaths.contains(e.entity.path)).toList();
    final selectedBytes =
        selectedEntries.fold<int>(0, (sum, e) => sum + e.sizeBytes);
    final allSelected =
        _entries.isNotEmpty && selectedEntries.length == _entries.length;
    final nasConnected = widget.nasController?.isConnected ?? false;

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
                if (_selectionMode)
                  LocalFilesSelectionBar(
                    selectedCount: selectedEntries.length,
                    totalCount: _entries.length,
                    selectedBytes: selectedBytes,
                    allSelected: allSelected,
                    nasConnected: nasConnected,
                    busy: _batchDeleting,
                    onCancel: () => setState(_exitSelectionMode),
                    onToggleSelectAll: _toggleSelectAll,
                    onUploadSelected: () => _uploadPathsToNas(
                      selectedEntries.map((e) => e.entity.path).toList(),
                    ),
                    onDeleteSelected: _confirmBatchDelete,
                  )
                else
                  LocalFilesBreadcrumbBar(
                    currentDir: _currentDir,
                    crumbs: crumbs,
                    canGoUp: _canGoUp,
                    hasEntries: _entries.isNotEmpty,
                    totalFolders: totalFolders,
                    totalFiles: totalFiles,
                    sortMode: _sortMode,
                    onGoUp: _goUp,
                    onGoRoot: _goToRoot,
                    onEnterFolder: _enterFolder,
                    onEnterSelectionMode: () => _enterSelectionMode(),
                    onChangeSort: (mode) {
                      setState(() {
                        _sortMode = mode;
                        final copy = List<LocalFsEntry>.from(_entries);
                        sortLocalFsEntries(copy, _sortMode);
                        _entries = copy;
                      });
                    },
                    onRefresh: _loadEntries,
                    onOpenInOs: () => LocalOpener.openFolderInOs(_currentDir),
                  ),
                const SizedBox(height: 12),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _error != null
                          ? Center(
                              child: Text(
                                _error!,
                                style: TextStyle(color: theme.colorScheme.error),
                              ),
                            )
                          : _entries.isEmpty
                              ? Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.folder_open_outlined,
                                        size: 52,
                                        color: theme.colorScheme.outline,
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        '当前目录还没有已下载的文件',
                                        style: theme.textTheme.bodyMedium?.copyWith(
                                          color: theme.colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        '下载完成后可在此查看文件夹、预览音视频/图片/文本或批量管理',
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: theme.colorScheme.outline,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : RefreshIndicator(
                                  onRefresh: _loadEntries,
                                  child: ListView.separated(
                                    itemCount: _entries.length,
                                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                                    itemBuilder: (context, index) {
                                      final entry = _entries[index];
                                      final isSelected =
                                          _selectedPaths.contains(entry.entity.path);
                                      return LocalFileEntryCard(
                                        entry: entry,
                                        selectionMode: _selectionMode,
                                        selected: isSelected,
                                        onTap: _selectionMode
                                            ? () => _toggleSelectPath(entry.entity.path)
                                            : () => _openEntry(entry),
                                        onLongPress: _selectionMode
                                            ? null
                                            : () => _enterSelectionMode(entry.entity.path),
                                        onOpenSystem: () => _openWithSystem(entry),
                                        onRevealOrShare: () async {
                                          try {
                                            if (Platform.isWindows) {
                                              if (entry.isDir) {
                                                await LocalOpener.openFolderInOs(entry.entity.path);
                                              } else {
                                                await LocalOpener.revealFileInOs(entry.entity.path);
                                              }
                                            } else if (Platform.isAndroid && !entry.isDir) {
                                              await LocalOpener.shareFileOnAndroid(
                                                entry.entity.path,
                                              );
                                            }
                                          } catch (e) {
                                            _showToast(e.toString(), isError: true);
                                          }
                                        },
                                        onCopyPath: () {
                                          Clipboard.setData(
                                            ClipboardData(text: entry.entity.path),
                                          );
                                          _showToast('已复制路径');
                                        },
                                        onUploadToNas: nasConnected
                                            ? () => _uploadPathsToNas([entry.entity.path])
                                            : null,
                                        onUploadAndShare: nasConnected
                                            ? () => _uploadAndShareToCircle(entry)
                                            : null,
                                        onDelete: () => _deleteEntry(entry),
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
}

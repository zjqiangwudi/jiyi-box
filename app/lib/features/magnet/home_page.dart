import 'dart:io';

import 'package:file_selector_windows/file_selector_windows.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models/torrent_models.dart';
import '../../core/utils/formatters.dart';
import '../circle/circle_page.dart';
import '../files/local_files_page.dart';
import '../nas/nas_controller.dart';
import '../nas/nas_space_page.dart';
import 'inspect_sheet.dart';
import 'magnet_controller.dart';
import 'task_detail_sheet.dart';
import 'widgets/home_status_widgets.dart';
import 'widgets/magnet_input_card.dart';
import 'widgets/task_card.dart';

enum _TaskFilter { all, active, finished }

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.controller,
    required this.nasController,
  });

  final MagnetController controller;
  final NasController nasController;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController _magnetInput = TextEditingController();
  _TaskFilter _filter = _TaskFilter.all;
  int _tabIndex = 0;
  String? _browseTargetDir;
  String? _nasTargetPath;

  bool _selectionMode = false;
  final Set<int> _selectedTaskIds = <int>{};
  bool _batchBusy = false;

  MagnetController get _ctrl => widget.controller;
  NasController get _nasCtrl => widget.nasController;

  @override
  void dispose() {
    _magnetInput.dispose();
    super.dispose();
  }

  void _openFolderInApp(String folderPath) {
    setState(() {
      _exitSelectionMode();
      _browseTargetDir = folderPath;
      _tabIndex = 1;
    });
  }

  void _openNasFolder(String relPath) {
    setState(() {
      _exitSelectionMode();
      _nasTargetPath = relPath;
      _tabIndex = 2;
    });
  }

  void _openCircleTab() {
    setState(() {
      _exitSelectionMode();
      _tabIndex = 3;
    });
  }

  Future<void> _switchTargetMode(MagnetTargetMode mode) async {
    if (mode == MagnetTargetMode.nas && !_nasCtrl.isConnected) {
      setState(() {
        _exitSelectionMode();
        _tabIndex = 2;
      });
      _showToast('请先使用迹忆账号登录 NAS 服务端，再开启 NAS 离线下载');
      return;
    }
    setState(_exitSelectionMode);
    try {
      await _ctrl.setTargetMode(mode);
    } catch (e) {
      _showToast(e.toString(), isError: true);
    }
  }

  void _enterSelectionMode([int? initialTaskId]) {
    setState(() {
      _selectionMode = true;
      if (initialTaskId != null) {
        _selectedTaskIds.add(initialTaskId);
      }
    });
  }

  void _exitSelectionMode() {
    _selectionMode = false;
    _selectedTaskIds.clear();
  }

  void _toggleSelectTask(int id) {
    setState(() {
      if (!_selectedTaskIds.remove(id)) {
        _selectedTaskIds.add(id);
      }
    });
  }

  void _toggleSelectAll(List<TorrentTask> visibleTasks) {
    final visibleIds = visibleTasks.map((t) => t.id).toSet();
    final allSelected =
        visibleIds.isNotEmpty && visibleIds.every(_selectedTaskIds.contains);
    setState(() {
      if (allSelected) {
        _selectedTaskIds.removeAll(visibleIds);
      } else {
        _selectedTaskIds.addAll(visibleIds);
      }
    });
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _showToast('剪贴板里没有文本');
      return;
    }
    _magnetInput.text = text;
    setState(() {});
  }

  Future<void> _handleInspect() async {
    try {
      final result = await _ctrl.inspectMagnet(_magnetInput.text);
      if (!mounted) return;

      final isNas = _ctrl.isNasMode;
      final selection = await showModalBottomSheet<InspectSelectionResult>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: const BoxConstraints(maxWidth: 720),
        builder: (_) => InspectMagnetSheet(
          result: result,
          initialOutputFolder: _ctrl.downloadDir,
          isNasMode: isNas,
        ),
      );

      if (selection == null || !mounted) return;

      await _ctrl.startDownload(
        rawInput: result.magnet,
        onlyFiles: selection.selectedFileIds,
        customOutputFolder: isNas ? null : selection.outputFolder,
      );
      _magnetInput.clear();
      _showToast(isNas ? '已提交 NAS 离线下载：${result.name}' : '已开始下载：${result.name}');
    } catch (e) {
      _showToast(e.toString(), isError: true);
    }
  }

  Future<void> _handleDirectDownload() async {
    try {
      final isNas = _ctrl.isNasMode;
      final task = await _ctrl.startDownload(rawInput: _magnetInput.text);
      _magnetInput.clear();
      _showToast(isNas ? '已提交 NAS 离线任务：${task.name}' : '已加入下载列表：${task.name}');
    } catch (e) {
      _showToast(e.toString(), isError: true);
    }
  }

  Future<void> _handlePickDefaultDir() async {
    if (!Platform.isWindows) {
      _openFolderInApp(_ctrl.downloadDir);
      return;
    }
    final selected = await FileSelectorWindows().getDirectoryPath(
      initialDirectory: _ctrl.downloadDir,
      confirmButtonText: '选择此目录',
    );
    if (selected != null && selected.trim().isNotEmpty) {
      await _ctrl.setDownloadDir(selected);
      _showToast('默认保存目录已更新');
    }
  }

  Future<void> _confirmDelete(TorrentTask task) async {
    final isNas = _ctrl.isNasMode;
    var deleteFiles = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(isNas ? '移除 NAS 离线任务' : '移除任务'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('确定要移除「${task.name}」吗？'),
              const SizedBox(height: 12),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: deleteFiles,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(isNas ? '同时删除 NAS 上已下载的文件' : '同时删除已下载的本地文件'),
                onChanged: (v) => setDialogState(() => deleteFiles = v ?? false),
              ),
            ],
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
              child: const Text('移除'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      await _ctrl.deleteTask(task.id, deleteFiles: deleteFiles);
      _showToast(
        deleteFiles
            ? (isNas ? '已移除任务并删除 NAS 文件' : '已移除任务并删除本地文件')
            : '已移除任务',
      );
    } catch (e) {
      _showToast(e.toString(), isError: true);
    }
  }

  Future<void> _confirmBatchDelete(List<TorrentTask> visibleTasks) async {
    final isNas = _ctrl.isNasMode;
    final targetTasks =
        visibleTasks.where((t) => _selectedTaskIds.contains(t.id)).toList();
    if (targetTasks.isEmpty) return;

    final downloadedBytes =
        targetTasks.fold<int>(0, (sum, t) => sum + t.progressBytes);
    var deleteFiles = false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('批量移除 ${targetTasks.length} 个任务'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '已选择 ${targetTasks.length} 个${isNas ? ' NAS 离线' : ''}磁力任务（已下载数据约 ${formatBytes(downloadedBytes)}）。',
              ),
              const SizedBox(height: 12),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: deleteFiles,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(isNas ? '同时彻底删除 NAS 上已下载文件' : '同时彻底删除本地已下载文件'),
                subtitle: const Text('勾选后将同步清理对应磁盘文件，不可恢复'),
                onChanged: (v) => setDialogState(() => deleteFiles = v ?? false),
              ),
            ],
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
              child: Text('移除 (${targetTasks.length})'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;

    setState(() => _batchBusy = true);
    try {
      final (ok, failed) = await _ctrl.deleteTasks(
        targetTasks.map((t) => t.id),
        deleteFiles: deleteFiles,
      );
      if (!mounted) return;
      setState(() {
        _batchBusy = false;
        _exitSelectionMode();
      });
      final msg = failed == 0
          ? (deleteFiles
              ? '已批量移除 $ok 个任务并删除${isNas ? ' NAS ' : '本地'}文件'
              : '已批量移除 $ok 个任务')
          : '已移除 $ok 个任务，$failed 个失败';
      _showToast(msg, isError: failed > 0);
    } catch (e) {
      if (mounted) setState(() => _batchBusy = false);
      _showToast(e.toString(), isError: true);
    }
  }

  Future<void> _batchPauseOrResume(
    List<TorrentTask> visibleTasks, {
    required bool pause,
  }) async {
    final ids = visibleTasks
        .where((t) => _selectedTaskIds.contains(t.id) && !t.finished)
        .map((t) => t.id)
        .toList();
    if (ids.isEmpty) {
      _showToast('所选任务中没有可操作的未完成任务');
      return;
    }
    setState(() => _batchBusy = true);
    try {
      final (ok, failed) =
          pause ? await _ctrl.pauseTasks(ids) : await _ctrl.resumeTasks(ids);
      if (!mounted) return;
      setState(() => _batchBusy = false);
      final actionLabel = pause ? '暂停' : '恢复';
      _showToast(
        failed == 0 ? '已$actionLabel $ok 个任务' : '已$actionLabel $ok 个，$failed 个失败',
        isError: failed > 0,
      );
    } catch (e) {
      if (mounted) setState(() => _batchBusy = false);
      _showToast(e.toString(), isError: true);
    }
  }

  void _openDetail(TorrentTask task) {
    final isNas = _ctrl.isNasMode;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 720),
      builder: (_) => TaskDetailSheet(
        controller: _ctrl,
        taskId: task.id,
        isNasMode: isNas,
        onBrowseFolder: isNas ? null : _openFolderInApp,
        onBrowseNasDownloads: isNas ? () => _openNasFolder('downloads') : null,
      ),
    );
  }

  void _showToast(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Theme.of(context).colorScheme.error : null,
      ),
    );
  }

  List<TorrentTask> _filteredTasks(List<TorrentTask> all) {
    switch (_filter) {
      case _TaskFilter.all:
        return all;
      case _TaskFilter.active:
        return all.where((t) => !t.finished).toList();
      case _TaskFilter.finished:
        return all.where((t) => t.finished).toList();
    }
  }

  Widget _buildTasksTab(BuildContext context) {
    final theme = Theme.of(context);
    final isNas = _ctrl.isNasMode;
    final visibleTasks = _filteredTasks(_ctrl.tasks);
    final busy = _ctrl.isInspecting || _ctrl.isSubmitting || _batchBusy;
    final targetReady = _ctrl.isActiveTargetReady;

    final existingIds = _ctrl.tasks.map((t) => t.id).toSet();
    _selectedTaskIds.removeWhere((id) => !existingIds.contains(id));

    final visibleSelectedCount =
        visibleTasks.where((t) => _selectedTaskIds.contains(t.id)).length;
    final allVisibleSelected =
        visibleTasks.isNotEmpty && visibleSelectedCount == visibleTasks.length;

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
                if (!isNas && _ctrl.bootState == EngineBootState.failed)
                  EngineErrorBanner(
                    message: _ctrl.bootError ?? '未知引擎启动错误',
                    onRetry: _ctrl.initialize,
                  ),
                if (!_selectionMode) ...[
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SegmentedButton<MagnetTargetMode>(
                        segments: [
                          const ButtonSegment(
                            value: MagnetTargetMode.local,
                            icon: Icon(Icons.computer_rounded, size: 17),
                            label: Text('本机下载'),
                          ),
                          ButtonSegment(
                            value: MagnetTargetMode.nas,
                            icon: const Icon(Icons.dns_outlined, size: 17),
                            label: Text(
                              _nasCtrl.isConnected ? 'NAS 离线' : 'NAS 离线 (未登录)',
                            ),
                          ),
                        ],
                        selected: {_ctrl.targetMode},
                        showSelectedIcon: false,
                        onSelectionChanged: (v) => _switchTargetMode(v.first),
                        style: const ButtonStyle(
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                      if (isNas)
                        Text(
                          '当前由 NAS 离线引擎执行 · ${_nasCtrl.displayAccountName}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  MagnetInputCard(
                    textController: _magnetInput,
                    enabled: targetReady && !busy,
                    isInspecting: _ctrl.isInspecting,
                    isSubmitting: _ctrl.isSubmitting,
                    isNasMode: isNas,
                    downloadDir: _ctrl.downloadDir,
                    onPaste: _pasteFromClipboard,
                    onInspect: _handleInspect,
                    onDirectDownload: _handleDirectDownload,
                    onChangeDir: isNas
                        ? () => _openNasFolder('downloads')
                        : _handlePickDefaultDir,
                    onBrowseDir: isNas
                        ? () => _openNasFolder('downloads')
                        : (_ctrl.downloadDir.isNotEmpty
                            ? () => _openFolderInApp(_ctrl.downloadDir)
                            : null),
                    onOpenDirOs:
                        !isNas && Platform.isWindows && _ctrl.downloadDir.isNotEmpty
                            ? () => _ctrl.openFolderOnDesktop(_ctrl.downloadDir)
                            : null,
                  ),
                  const SizedBox(height: 16),
                ],
                if (_selectionMode)
                  BatchTaskActionBar(
                    selectedCount: visibleSelectedCount,
                    totalCount: visibleTasks.length,
                    allSelected: allVisibleSelected,
                    busy: _batchBusy,
                    onToggleAll: () => _toggleSelectAll(visibleTasks),
                    onPauseSelected: () =>
                        _batchPauseOrResume(visibleTasks, pause: true),
                    onResumeSelected: () =>
                        _batchPauseOrResume(visibleTasks, pause: false),
                    onDeleteSelected: () => _confirmBatchDelete(visibleTasks),
                    onCancel: () => setState(_exitSelectionMode),
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            isNas
                                ? 'NAS 离线任务（${_ctrl.tasks.length}）'
                                : '本地下载任务（${_ctrl.tasks.length}）',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (visibleTasks.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            TextButton.icon(
                              onPressed: () => _enterSelectionMode(),
                              icon: const Icon(Icons.checklist_rounded, size: 18),
                              label: const Text('多选'),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          ],
                        ],
                      ),
                      SegmentedButton<_TaskFilter>(
                        segments: const [
                          ButtonSegment(value: _TaskFilter.all, label: Text('全部')),
                          ButtonSegment(value: _TaskFilter.active, label: Text('进行中')),
                          ButtonSegment(value: _TaskFilter.finished, label: Text('已完成')),
                        ],
                        selected: {_filter},
                        showSelectedIcon: false,
                        onSelectionChanged: (v) => setState(() => _filter = v.first),
                        style: const ButtonStyle(
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: 12),
                Expanded(
                  child: visibleTasks.isEmpty
                      ? EmptyTaskPlaceholder(
                          hasAnyTask: _ctrl.tasks.isNotEmpty,
                          isNasMode: isNas,
                        )
                      : ListView.separated(
                          itemCount: visibleTasks.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final task = visibleTasks[index];
                            final isSelected = _selectedTaskIds.contains(task.id);
                            return TaskCard(
                              task: task,
                              selectionMode: _selectionMode,
                              selected: isSelected,
                              onTap: _selectionMode
                                  ? () => _toggleSelectTask(task.id)
                                  : () => _openDetail(task),
                              onLongPress: _selectionMode
                                  ? null
                                  : () => _enterSelectionMode(task.id),
                              onTogglePause: () async {
                                try {
                                  await _ctrl.togglePause(task);
                                } catch (e) {
                                  _showToast(e.toString(), isError: true);
                                }
                              },
                              onBrowseFolder: isNas
                                  ? () => _openNasFolder('downloads')
                                  : () => _openFolderInApp(task.outputFolder),
                              onOpenFolderOs: !isNas && Platform.isWindows
                                  ? () => _ctrl.openFolderOnDesktop(task.outputFolder)
                                  : null,
                              onDelete: () => _confirmDelete(task),
                            );
                          },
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
    final isWide = MediaQuery.sizeOf(context).width >= 760;

    return ListenableBuilder(
      listenable: Listenable.merge([_ctrl, _nasCtrl]),
      builder: (context, _) {
        final Widget content;
        if (_tabIndex == 0) {
          content = _buildTasksTab(context);
        } else if (_tabIndex == 1) {
          content = LocalFilesPage(
            rootDir: _ctrl.downloadDir,
            initialDir: _browseTargetDir,
            onNavigateReset: () => setState(() => _browseTargetDir = null),
            nasController: _nasCtrl,
            onOpenNasSpace: () => _openNasFolder('private'),
            onOpenCircleTab: _openCircleTab,
          );
        } else if (_tabIndex == 2) {
          content = NasSpacePage(
            controller: _nasCtrl,
            localDownloadRoot: _ctrl.downloadDir,
            initialPath: _nasTargetPath,
            onNavigateReset: () => setState(() => _nasTargetPath = null),
            onOpenLocalFolder: _openFolderInApp,
            onOpenCircleTab: _openCircleTab,
          );
        } else {
          content = CirclePage(
            nasController: _nasCtrl,
            localDownloadRoot: _ctrl.downloadDir,
            onOpenNasSpace: () => _openNasFolder(''),
            onOpenNasFolder: _openNasFolder,
            onOpenLocalFolder: _openFolderInApp,
          );
        }

        return Scaffold(
          appBar: AppBar(
            title: const Row(
              children: [
                Icon(Icons.inventory_2_outlined, size: 22),
                SizedBox(width: 8),
                Text('迹忆磁匣'),
              ],
            ),
            actions: [
              NasStatusPill(
                nasController: _nasCtrl,
                onTap: () => setState(() {
                  _exitSelectionMode();
                  _tabIndex = 2;
                }),
              ),
              const SizedBox(width: 8),
              EngineStatusBadge(controller: _ctrl),
              const SizedBox(width: 12),
            ],
          ),
          body: isWide
              ? Row(
                  children: [
                    NavigationRail(
                      selectedIndex: _tabIndex,
                      onDestinationSelected: (i) => setState(() {
                        _exitSelectionMode();
                        _tabIndex = i;
                      }),
                      labelType: NavigationRailLabelType.all,
                      backgroundColor: Colors.white,
                      destinations: const [
                        NavigationRailDestination(
                          icon: Icon(Icons.download_outlined),
                          selectedIcon: Icon(Icons.download_rounded),
                          label: Text('磁力任务'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.folder_outlined),
                          selectedIcon: Icon(Icons.folder_rounded),
                          label: Text('本地文件'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.dns_outlined),
                          selectedIcon: Icon(Icons.dns_rounded),
                          label: Text('NAS 空间'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.groups_outlined),
                          selectedIcon: Icon(Icons.groups_rounded),
                          label: Text('小圈子'),
                        ),
                      ],
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: content),
                  ],
                )
              : content,
          bottomNavigationBar: isWide
              ? null
              : NavigationBar(
                  selectedIndex: _tabIndex,
                  onDestinationSelected: (i) => setState(() {
                    _exitSelectionMode();
                    _tabIndex = i;
                  }),
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.download_outlined),
                      selectedIcon: Icon(Icons.download_rounded),
                      label: '磁力任务',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.folder_outlined),
                      selectedIcon: Icon(Icons.folder_rounded),
                      label: '本地文件',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.dns_outlined),
                      selectedIcon: Icon(Icons.dns_rounded),
                      label: 'NAS 空间',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.groups_outlined),
                      selectedIcon: Icon(Icons.groups_rounded),
                      label: '小圈子',
                    ),
                  ],
                ),
        );
      },
    );
  }
}

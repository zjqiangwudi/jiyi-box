import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models/torrent_models.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/local_opener.dart';
import '../preview/file_preview_helper.dart';
import '../preview/media_player_page.dart';
import 'magnet_controller.dart';

class TaskDetailSheet extends StatefulWidget {
  const TaskDetailSheet({
    super.key,
    required this.controller,
    required this.taskId,
    this.isNasMode = false,
    this.onBrowseFolder,
    this.onBrowseNasDownloads,
  });

  final MagnetController controller;
  final int taskId;
  final bool isNasMode;
  final ValueChanged<String>? onBrowseFolder;
  final VoidCallback? onBrowseNasDownloads;

  @override
  State<TaskDetailSheet> createState() => _TaskDetailSheetState();
}

class _TaskDetailSheetState extends State<TaskDetailSheet> {
  TorrentTaskDetail? _detail;
  String? _error;
  Timer? _timer;
  bool _reannouncing = false;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _load());
  }

  Future<void> _load() async {
    try {
      final detail = await widget.controller.fetchDetail(widget.taskId);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _openTaskFile(
    TorrentTaskDetail detail,
    TorrentFileInfo file,
    String localPath,
    bool isComplete,
  ) async {
    final isMedia = isMediaFileName(file.name);

    if (widget.isNasMode) {
      if (isMedia) {
        await _streamTaskMedia(detail, file);
        return;
      }
      if (widget.onBrowseNasDownloads != null) {
        Navigator.of(context).pop();
        widget.onBrowseNasDownloads!();
      }
      return;
    }

    final existsOnDisk = File(localPath).existsSync();

    // If completely downloaded on disk, prefer direct local playback/preview.
    if (existsOnDisk && isComplete) {
      final siblingPaths = detail.files
          .map((f) => resolveLocalTorrentFilePath(detail.task.outputFolder, f.path))
          .toList();
      await openLocalFileSmart(context, localPath, siblingFiles: siblingPaths);
      return;
    }

    // For in-progress video/audio files, launch built-in streaming ("边下边播").
    if (isMedia) {
      await _streamTaskMedia(detail, file);
      return;
    }

    if (existsOnDisk) {
      final siblingPaths = detail.files
          .map((f) => resolveLocalTorrentFilePath(detail.task.outputFolder, f.path))
          .toList();
      await openLocalFileSmart(context, localPath, siblingFiles: siblingPaths);
    }
  }

  Future<void> _streamTaskMedia(TorrentTaskDetail detail, TorrentFileInfo target) async {
    final targetKind = classifyFileName(target.name);
    final isAudio = targetKind == LocalFileKind.audio;

    final items = <MediaSourceItem>[];
    final externalSubs = <ExternalSubtitleOption>[];
    var initialIndex = 0;

    for (final f in detail.files) {
      final url = widget.controller.streamUrlForFile(detail.task.id, f.id);
      if (url == null) continue;
      final fileComplete = detail.task.finished || f.progress >= 0.999;

      final localPath = widget.isNasMode
          ? ''
          : resolveLocalTorrentFilePath(detail.task.outputFolder, f.path);
      final localDone = !widget.isNasMode &&
          File(localPath).existsSync() &&
          fileComplete;

      if (isSubtitleFileName(f.name)) {
        externalSubs.add(
          ExternalSubtitleOption(
            label: f.name,
            uri: localDone ? localPath : url,
          ),
        );
        continue;
      }

      final k = classifyFileName(f.name);
      if ((isAudio && k == LocalFileKind.audio) ||
          (!isAudio && k == LocalFileKind.video)) {
        if (f.id == target.id) {
          initialIndex = items.length;
        }
        items.add(
          MediaSourceItem(
            title: f.name,
            uri: localDone ? localPath : url,
            isAudio: isAudio,
            isStreaming: !localDone,
            localFilePath: localDone ? localPath : null,
            sourceLabel: widget.isNasMode
                ? (fileComplete ? 'NAS 在线' : 'NAS 边下边播')
                : null,
          ),
        );
      }
    }

    if (items.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前无法获取磁力流地址，请确认引擎运行正常')),
      );
      return;
    }

    await openStreamingMedia(
      context,
      items: items,
      initialIndex: initialIndex,
      externalSubtitles: externalSubs,
    );
  }

  Future<void> _openWithSystem(String localPath) async {
    try {
      await LocalOpener.openFileWithSystem(localPath);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    }
  }

  Future<void> _revealOrShare(String localPath) async {
    try {
      if (Platform.isWindows) {
        await LocalOpener.revealFileInOs(localPath);
      } else if (Platform.isAndroid) {
        await LocalOpener.shareFileOnAndroid(localPath);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    }
  }

  Future<void> _reannounce() async {
    setState(() => _reannouncing = true);
    try {
      await widget.controller.reannounceTask(widget.taskId);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已重新向全部 Tracker 和 DHT 发起搜源')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _reannouncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final detail = _detail;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: detail == null
            ? SizedBox(
                height: 180,
                child: Center(
                  child: _error != null
                      ? Text(_error!, style: TextStyle(color: theme.colorScheme.error))
                      : const CircularProgressIndicator(),
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          detail.task.name,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    children: [
                      if (widget.isNasMode)
                        const _InfoChip(label: 'NAS 离线任务'),
                      _InfoChip(
                        label: formatStateLabel(detail.task.state, detail.task.finished),
                      ),
                      _InfoChip(
                        label:
                            '${formatBytes(detail.task.progressBytes)} / ${formatBytes(detail.task.totalBytes)}',
                      ),
                      _InfoChip(
                        label: '↓ ${formatSpeed(detail.task.downloadSpeedBps)}',
                      ),
                      _InfoChip(
                        label: '节点 ${detail.task.peersLive}/${detail.task.peersSeen}',
                      ),
                      if (detail.task.peersLive > 0)
                        _InfoChip(
                          label:
                              'TCP ${detail.task.peersLiveTcp} · uTP ${detail.task.peersLiveUtp}${detail.task.peersLiveSeeders > 0 ? ' · 做种 ${detail.task.peersLiveSeeders}' : ''}',
                        ),
                      if (detail.task.peersConnecting > 0)
                        _InfoChip(label: '连接中 ${detail.task.peersConnecting}'),
                      if (detail.task.peersDead > 0)
                        _InfoChip(label: '不可达 ${detail.task.peersDead}'),
                      if (detail.task.peersNotNeeded > 0)
                        _InfoChip(label: '无分片 ${detail.task.peersNotNeeded}'),
                      if (detail.task.isPrivate)
                        const _InfoChip(label: '私有 PT 种子'),
                    ],
                  ),
                  if (detail.task.stallDiagnosticHint != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade700.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: Colors.amber.shade700.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 18,
                            color: Colors.amber.shade900,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              detail.task.stallDiagnosticHint!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: Colors.amber.shade900,
                              ),
                            ),
                          ),
                          if (!detail.task.isPrivate)
                            TextButton(
                              onPressed: _reannouncing ? null : _reannounce,
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                              ),
                              child: Text(_reannouncing ? '搜源中…' : '重新搜源'),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerLowest,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: theme.colorScheme.outlineVariant),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          widget.isNasMode
                              ? Icons.dns_outlined
                              : Icons.folder_outlined,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            widget.isNasMode
                                ? 'NAS 存储路径：${detail.task.outputFolder}'
                                : detail.task.outputFolder,
                            style: theme.textTheme.bodySmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (widget.isNasMode && widget.onBrowseNasDownloads != null)
                          TextButton.icon(
                            onPressed: () {
                              Navigator.of(context).pop();
                              widget.onBrowseNasDownloads!();
                            },
                            icon: const Icon(Icons.folder_open_outlined, size: 17),
                            label: const Text('打开 NAS 目录'),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        if (!widget.isNasMode && widget.onBrowseFolder != null)
                          IconButton(
                            tooltip: '在应用内浏览此文件夹',
                            onPressed: () {
                              Navigator.of(context).pop();
                              widget.onBrowseFolder!(detail.task.outputFolder);
                            },
                            icon: const Icon(Icons.folder_open_outlined, size: 18),
                          ),
                        IconButton(
                          tooltip: '复制路径',
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: detail.task.outputFolder),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('已复制保存路径')),
                            );
                          },
                          icon: const Icon(Icons.copy_outlined, size: 18),
                        ),
                        if (!widget.isNasMode && Platform.isWindows)
                          IconButton(
                            tooltip: '在资源管理器中打开',
                            onPressed: () => widget.controller
                                .openFolderOnDesktop(detail.task.outputFolder),
                            icon: const Icon(Icons.launch_outlined, size: 18),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text(
                        '文件清单（${detail.files.length}）',
                        style: theme.textTheme.labelLarge,
                      ),
                      const Spacer(),
                      Text(
                        widget.isNasMode
                            ? '音视频支持 NAS 边下边播，其它文件可在 NAS 空间查看'
                            : '音视频支持内置播放与边下边播',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 360),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: detail.files.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final file = detail.files[index];
                          final localPath = widget.isNasMode
                              ? ''
                              : resolveLocalTorrentFilePath(
                                  detail.task.outputFolder,
                                  file.path,
                                );
                          final existsOnDisk =
                              !widget.isNasMode && File(localPath).existsSync();
                          final isComplete = file.included &&
                              (detail.task.finished || file.progress >= 0.999);
                          final isMedia = isMediaFileName(file.name);
                          final canStreamNow = widget.isNasMode
                              ? (isMedia && file.included)
                              : (isMedia && file.included && !isComplete);
                          final canTap = widget.isNasMode
                              ? (canStreamNow ||
                                  (isComplete && widget.onBrowseNasDownloads != null))
                              : (canStreamNow ||
                                  (existsOnDisk &&
                                      (isComplete || file.progressBytes > 0)));
                          final inApp = canPreviewInApp(file.name);

                          final suffix = widget.isNasMode
                              ? (isMedia && file.included
                                  ? (isComplete ? ' · NAS 在线播放' : ' · NAS 边下边播')
                                  : (isComplete ? ' · 可在 NAS 空间查看' : ''))
                              : (isComplete && existsOnDisk
                                  ? ' · 可播放/打开'
                                  : canStreamNow
                                      ? ' · 支持边下边播'
                                      : '');

                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            onTap: canTap
                                ? () => _openTaskFile(detail, file, localPath, isComplete)
                                : null,
                            leading: Icon(
                              iconForFileName(file.name),
                              color: isComplete
                                  ? Colors.green.shade700
                                  : file.included
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.outline,
                            ),
                            title: Text(
                              file.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: file.included
                                    ? null
                                    : theme.colorScheme.onSurfaceVariant,
                                fontWeight: isComplete ? FontWeight.w600 : null,
                              ),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  file.included
                                      ? '${formatBytes(file.progressBytes)} / ${formatBytes(file.length)} (${(file.progress * 100).toStringAsFixed(1)}%)$suffix'
                                      : '未勾选 · ${formatBytes(file.length)}',
                                  style: theme.textTheme.bodySmall,
                                ),
                                if (file.included && !isComplete) ...[
                                  const SizedBox(height: 4),
                                  LinearProgressIndicator(
                                    value: file.progress,
                                    minHeight: 4,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ],
                              ],
                            ),
                            trailing: canTap
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: isMedia
                                            ? (isComplete
                                                ? (widget.isNasMode ? 'NAS 在线播放' : '内置播放')
                                                : (widget.isNasMode ? 'NAS 边下边播' : '边下边播'))
                                            : (widget.isNasMode
                                                ? '在 NAS 空间查看'
                                                : (inApp ? '内置预览' : '用系统应用打开')),
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () =>
                                            _openTaskFile(detail, file, localPath, isComplete),
                                        icon: Icon(
                                          isMedia
                                              ? Icons.play_circle_outline_rounded
                                              : (widget.isNasMode
                                                  ? Icons.folder_open_outlined
                                                  : (inApp
                                                      ? Icons.visibility_outlined
                                                      : Icons.open_in_new_rounded)),
                                          size: 21,
                                          color: isMedia ? theme.colorScheme.primary : null,
                                        ),
                                      ),
                                      if (!widget.isNasMode && existsOnDisk)
                                        PopupMenuButton<String>(
                                          iconSize: 19,
                                          onSelected: (action) {
                                            if (action == 'system') {
                                              _openWithSystem(localPath);
                                            } else if (action == 'reveal') {
                                              _revealOrShare(localPath);
                                            }
                                          },
                                          itemBuilder: (_) => [
                                            const PopupMenuItem(
                                              value: 'system',
                                              child: Text('用系统应用打开'),
                                            ),
                                            PopupMenuItem(
                                              value: 'reveal',
                                              child: Text(
                                                Platform.isWindows
                                                    ? '在资源管理器中定位'
                                                    : '发送到其他应用',
                                              ),
                                            ),
                                          ],
                                        ),
                                    ],
                                  )
                                : null,
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(label, style: theme.textTheme.labelSmall),
    );
  }
}

import 'package:flutter/material.dart';

import '../../../core/models/torrent_models.dart';
import '../../../core/utils/formatters.dart';

class BatchTaskActionBar extends StatelessWidget {
  const BatchTaskActionBar({
    super.key,
    required this.selectedCount,
    required this.totalCount,
    required this.allSelected,
    required this.busy,
    required this.onToggleAll,
    required this.onPauseSelected,
    required this.onResumeSelected,
    required this.onDeleteSelected,
    required this.onCancel,
  });

  final int selectedCount;
  final int totalCount;
  final bool allSelected;
  final bool busy;
  final VoidCallback onToggleAll;
  final VoidCallback onPauseSelected;
  final VoidCallback onResumeSelected;
  final VoidCallback onDeleteSelected;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.colorScheme.primary.withValues(alpha: 0.35)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '退出多选',
                  visualDensity: VisualDensity.compact,
                  onPressed: busy ? null : onCancel,
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
                Text(
                  '已选 $selectedCount / $totalCount 项',
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 6),
                TextButton(
                  onPressed: busy ? null : onToggleAll,
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  child: Text(allSelected ? '取消全选' : '全选'),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: (!busy && selectedCount > 0) ? onPauseSelected : null,
                  icon: const Icon(Icons.pause_rounded, size: 17),
                  label: const Text('暂停'),
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                ),
                OutlinedButton.icon(
                  onPressed: (!busy && selectedCount > 0) ? onResumeSelected : null,
                  icon: const Icon(Icons.play_arrow_rounded, size: 17),
                  label: const Text('继续'),
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                ),
                FilledButton.icon(
                  onPressed: (!busy && selectedCount > 0) ? onDeleteSelected : null,
                  icon: busy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.delete_outline, size: 18),
                  label: Text('批量删除 ($selectedCount)'),
                  style: FilledButton.styleFrom(
                    backgroundColor: theme.colorScheme.error,
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class TaskCard extends StatelessWidget {
  const TaskCard({
    super.key,
    required this.task,
    required this.selectionMode,
    required this.selected,
    required this.onTap,
    this.onLongPress,
    required this.onTogglePause,
    required this.onBrowseFolder,
    required this.onDelete,
    this.onOpenFolderOs,
  });

  final TorrentTask task;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback onTogglePause;
  final VoidCallback onBrowseFolder;
  final VoidCallback? onOpenFolderOs;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pct = (task.progress * 100).toStringAsFixed(1);
    final statusColor = task.finished
        ? Colors.green.shade700
        : task.isError
            ? theme.colorScheme.error
            : task.isPaused
                ? Colors.orange.shade700
                : theme.colorScheme.primary;

    return Card(
      elevation: 0,
      color: selected
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.32)
          : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? theme.colorScheme.primary : theme.colorScheme.outlineVariant,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (selectionMode) ...[
                Padding(
                  padding: const EdgeInsets.only(right: 8, top: 2),
                  child: Checkbox(
                    value: selected,
                    onChanged: (_) => onTap(),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            task.name,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            formatStateLabel(task.state, task.finished),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: statusColor,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    LinearProgressIndicator(
                      value: task.isInitializing ? null : task.progress,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(3),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 12,
                            runSpacing: 4,
                            children: [
                              Text(
                                '${formatBytes(task.progressBytes)} / ${formatBytes(task.totalBytes)} ($pct%)',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              if (!task.finished && !task.isPaused)
                                Text(
                                  '↓ ${formatSpeed(task.downloadSpeedBps)}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              Text(
                                '节点 ${task.peersLive}/${task.peersSeen}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              if (task.peersLiveUtp > 0)
                                Text(
                                  'uTP ${task.peersLiveUtp}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: Colors.teal.shade700,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              if (task.fileCount > 0)
                                Text(
                                  '${task.fileCount} 个文件',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (!selectionMode) ...[
                          if (!task.finished)
                            IconButton(
                              tooltip: task.isPaused ? '继续下载' : '暂停下载',
                              visualDensity: VisualDensity.compact,
                              onPressed: onTogglePause,
                              icon: Icon(
                                task.isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                              ),
                            ),
                          IconButton(
                            tooltip: '查看下载目录',
                            visualDensity: VisualDensity.compact,
                            onPressed: onBrowseFolder,
                            icon: const Icon(Icons.folder_open_outlined, size: 20),
                          ),
                          if (onOpenFolderOs != null)
                            IconButton(
                              tooltip: '在资源管理器中打开',
                              visualDensity: VisualDensity.compact,
                              onPressed: onOpenFolderOs,
                              icon: const Icon(Icons.launch_outlined, size: 19),
                            ),
                          IconButton(
                            tooltip: '移除任务',
                            visualDensity: VisualDensity.compact,
                            onPressed: onDelete,
                            icon: const Icon(Icons.delete_outline, size: 20),
                          ),
                        ],
                      ],
                    ),
                    if (task.stallDiagnosticHint != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        task.stallDiagnosticHint!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.amber.shade900,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    if (task.error != null && task.error!.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        task.error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

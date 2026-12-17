import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/utils/formatters.dart';
import 'local_fs_entry.dart';

class LocalFilesSelectionBar extends StatelessWidget {
  const LocalFilesSelectionBar({
    super.key,
    required this.selectedCount,
    required this.totalCount,
    required this.selectedBytes,
    required this.allSelected,
    required this.nasConnected,
    required this.busy,
    required this.onCancel,
    required this.onToggleSelectAll,
    required this.onUploadSelected,
    required this.onDeleteSelected,
  });

  final int selectedCount;
  final int totalCount;
  final int selectedBytes;
  final bool allSelected;
  final bool nasConnected;
  final bool busy;
  final VoidCallback onCancel;
  final VoidCallback onToggleSelectAll;
  final VoidCallback onUploadSelected;
  final VoidCallback onDeleteSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: theme.colorScheme.primary.withValues(alpha: 0.35),
        ),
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
                  '已选 $selectedCount / $totalCount 项 · ${formatBytes(selectedBytes)}',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 6),
                TextButton(
                  onPressed: busy ? null : onToggleSelectAll,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(allSelected ? '取消全选' : '全选'),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (nasConnected)
                  FilledButton.tonalIcon(
                    onPressed: (!busy && selectedCount > 0) ? onUploadSelected : null,
                    icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                    label: Text('上传到 NAS ($selectedCount)'),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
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

class LocalFilesBreadcrumbBar extends StatelessWidget {
  const LocalFilesBreadcrumbBar({
    super.key,
    required this.currentDir,
    required this.crumbs,
    required this.canGoUp,
    required this.hasEntries,
    required this.totalFolders,
    required this.totalFiles,
    required this.sortMode,
    required this.onGoUp,
    required this.onGoRoot,
    required this.onEnterFolder,
    required this.onEnterSelectionMode,
    required this.onChangeSort,
    required this.onRefresh,
    required this.onOpenInOs,
  });

  final String currentDir;
  final List<(String, String)> crumbs;
  final bool canGoUp;
  final bool hasEntries;
  final int totalFolders;
  final int totalFiles;
  final LocalFileSortMode sortMode;
  final VoidCallback onGoUp;
  final VoidCallback onGoRoot;
  final ValueChanged<String> onEnterFolder;
  final VoidCallback onEnterSelectionMode;
  final ValueChanged<LocalFileSortMode> onChangeSort;
  final VoidCallback onRefresh;
  final VoidCallback onOpenInOs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: '返回上级目录',
                  visualDensity: VisualDensity.compact,
                  onPressed: canGoUp ? onGoUp : null,
                  icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                ),
                IconButton(
                  tooltip: '回到默认下载根目录',
                  visualDensity: VisualDensity.compact,
                  onPressed: onGoRoot,
                  icon: const Icon(Icons.home_outlined, size: 20),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < crumbs.length; i++) ...[
                          if (i > 0)
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 2),
                              child: Icon(Icons.chevron_right, size: 16),
                            ),
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: i == crumbs.length - 1
                                ? null
                                : () => onEnterFolder(crumbs[i].$2),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              child: Text(
                                crumbs[i].$1,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: i == crumbs.length - 1
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: i == crumbs.length - 1
                                      ? theme.colorScheme.onSurface
                                      : theme.colorScheme.primary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (hasEntries)
                  IconButton(
                    tooltip: '批量多选删除',
                    visualDensity: VisualDensity.compact,
                    onPressed: onEnterSelectionMode,
                    icon: const Icon(Icons.checklist_rounded, size: 20),
                  ),
                PopupMenuButton<LocalFileSortMode>(
                  tooltip: '排序方式',
                  initialValue: sortMode,
                  onSelected: onChangeSort,
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: LocalFileSortMode.modifiedDesc,
                      child: Text('按修改时间（新到旧）'),
                    ),
                    PopupMenuItem(
                      value: LocalFileSortMode.name,
                      child: Text('按名称排序'),
                    ),
                    PopupMenuItem(
                      value: LocalFileSortMode.sizeDesc,
                      child: Text('按大小（大到小）'),
                    ),
                  ],
                  icon: const Icon(Icons.sort_rounded, size: 20),
                ),
                IconButton(
                  tooltip: '刷新列表',
                  visualDensity: VisualDensity.compact,
                  onPressed: onRefresh,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
                if (Platform.isWindows)
                  IconButton(
                    tooltip: '在资源管理器中打开当前目录',
                    visualDensity: VisualDensity.compact,
                    onPressed: onOpenInOs,
                    icon: const Icon(Icons.launch_outlined, size: 20),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    currentDir,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  '$totalFolders 个文件夹 · $totalFiles 个文件',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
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

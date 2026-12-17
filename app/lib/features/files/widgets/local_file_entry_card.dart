import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/utils/formatters.dart';
import 'local_fs_entry.dart';

class LocalFileEntryCard extends StatelessWidget {
  const LocalFileEntryCard({
    super.key,
    required this.entry,
    required this.selectionMode,
    required this.selected,
    required this.onTap,
    this.onLongPress,
    required this.onOpenSystem,
    required this.onRevealOrShare,
    required this.onCopyPath,
    this.onUploadToNas,
    this.onUploadAndShare,
    required this.onDelete,
  });

  final LocalFsEntry entry;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback onOpenSystem;
  final VoidCallback onRevealOrShare;
  final VoidCallback onCopyPath;
  final VoidCallback? onUploadToNas;
  final VoidCallback? onUploadAndShare;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kind = entry.isDir ? null : classifyFileName(entry.name);
    final inAppPreviewable = !entry.isDir && canPreviewInApp(entry.name);

    return Card(
      elevation: 0,
      color: selected
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.32)
          : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected ? theme.colorScheme.primary : theme.colorScheme.outlineVariant,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: ListTile(
        onTap: onTap,
        onLongPress: onLongPress,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selectionMode)
              Checkbox(
                value: selected,
                onChanged: (_) => onTap(),
                visualDensity: VisualDensity.compact,
              ),
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: (entry.isDir ? Colors.amber.shade700 : theme.colorScheme.primary)
                    .withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                entry.isDir ? Icons.folder_rounded : iconForFileName(entry.name),
                color: entry.isDir ? Colors.amber.shade800 : theme.colorScheme.primary,
              ),
            ),
          ],
        ),
        title: Text(
          entry.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        subtitle: Wrap(
          spacing: 8,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (entry.isDir)
              Text(
                '${entry.childCount} 个文件 · ${formatBytes(entry.sizeBytes)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  isMediaFileName(entry.name)
                      ? '${labelForFileKind(kind!)} · 内置播放'
                      : (inAppPreviewable
                          ? '${labelForFileKind(kind!)} · 内置预览'
                          : labelForFileKind(kind!)),
                  style: theme.textTheme.labelSmall,
                ),
              ),
              Text(
                formatBytes(entry.sizeBytes),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            Text(
              formatTimestamp(entry.modified),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ],
        ),
        trailing: selectionMode
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!entry.isDir)
                    IconButton(
                      tooltip: isMediaFileName(entry.name)
                          ? '内置播放'
                          : (inAppPreviewable ? '内置预览' : '用系统程序打开'),
                      visualDensity: VisualDensity.compact,
                      onPressed: onTap,
                      icon: Icon(
                        isMediaFileName(entry.name)
                            ? Icons.play_circle_outline_rounded
                            : (inAppPreviewable
                                ? Icons.visibility_outlined
                                : Icons.open_in_new_rounded),
                        size: 21,
                        color: isMediaFileName(entry.name) ? theme.colorScheme.primary : null,
                      ),
                    ),
                  PopupMenuButton<String>(
                    onSelected: (action) {
                      switch (action) {
                        case 'upload_share':
                          onUploadAndShare?.call();
                        case 'upload_nas':
                          onUploadToNas?.call();
                        case 'open_system':
                          onOpenSystem();
                        case 'reveal':
                          onRevealOrShare();
                        case 'copy':
                          onCopyPath();
                        case 'delete':
                          onDelete();
                      }
                    },
                    itemBuilder: (_) => [
                      if (onUploadAndShare != null)
                        PopupMenuItem(
                          value: 'upload_share',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.ios_share_rounded,
                              size: 18,
                              color: theme.colorScheme.primary,
                            ),
                            title: const Text('上传并分享到小圈子'),
                          ),
                        ),
                      if (onUploadToNas != null)
                        PopupMenuItem(
                          value: 'upload_nas',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.cloud_upload_outlined,
                              size: 18,
                              color: theme.colorScheme.primary,
                            ),
                            title: Text(entry.isDir ? '上传整个文件夹到 NAS' : '上传到 NAS'),
                          ),
                        ),
                      if (!entry.isDir)
                        const PopupMenuItem(
                          value: 'open_system',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.open_in_new_rounded, size: 18),
                            title: Text('用系统应用打开'),
                          ),
                        ),
                      if (Platform.isWindows)
                        PopupMenuItem(
                          value: 'reveal',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.folder_open_outlined, size: 18),
                            title: Text(entry.isDir ? '在资源管理器中打开' : '在资源管理器中定位'),
                          ),
                        ),
                      if (Platform.isAndroid && !entry.isDir)
                        const PopupMenuItem(
                          value: 'reveal',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.share_outlined, size: 18),
                            title: Text('发送到其他应用'),
                          ),
                        ),
                      const PopupMenuItem(
                        value: 'copy',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.copy_outlined, size: 18),
                          title: Text('复制本地路径'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.delete_outline, size: 18, color: Colors.red),
                          title: Text('删除', style: TextStyle(color: Colors.red)),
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

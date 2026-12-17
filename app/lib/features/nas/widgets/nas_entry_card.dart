import 'package:flutter/material.dart';

import '../../../core/models/nas_models.dart';
import '../../../core/utils/formatters.dart';

class NasSmallBadge extends StatelessWidget {
  const NasSmallBadge({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}

class NasEntryCard extends StatelessWidget {
  const NasEntryCard({
    super.key,
    required this.entry,
    required this.selectionMode,
    required this.selected,
    required this.onTap,
    this.onLongPress,
    this.onShare,
    required this.onDownload,
    required this.onCopyUrl,
    required this.onDelete,
  });

  final NasEntry entry;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onShare;
  final VoidCallback onDownload;
  final VoidCallback onCopyUrl;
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
                color: (entry.relPath == 'private'
                        ? Colors.deepPurple.shade600
                        : entry.isDir
                            ? Colors.teal.shade700
                            : theme.colorScheme.primary)
                    .withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                entry.isDir
                    ? (entry.relPath == 'private'
                        ? Icons.lock_rounded
                        : entry.relPath == 'downloads'
                            ? Icons.cloud_download_rounded
                            : entry.relPath == 'uploads'
                                ? Icons.cloud_upload_rounded
                                : Icons.folder_rounded)
                    : iconForFileName(entry.name),
                color: entry.relPath == 'private'
                    ? Colors.deepPurple.shade600
                    : entry.isDir
                        ? Colors.teal.shade700
                        : theme.colorScheme.primary,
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
            if (entry.isDir && entry.protected)
              NasSmallBadge(
                label: entry.relPath == 'private'
                    ? '默认上传 · 仅自己可见'
                    : entry.relPath == 'uploads'
                        ? '全员可见'
                        : '离线下载目录',
                color: entry.relPath == 'private'
                    ? Colors.deepPurple.shade600
                    : Colors.teal.shade700,
              )
            else if (entry.isPrivate && !entry.protected)
              NasSmallBadge(
                label: '不公开',
                color: Colors.deepPurple.shade600,
              ),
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
                      ? '${labelForFileKind(kind!)} · NAS 在线播放'
                      : (inAppPreviewable
                          ? '${labelForFileKind(kind!)} · 在线预览'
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
            if (entry.modifiedTs > 0)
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
                  if (!entry.isDir && inAppPreviewable)
                    IconButton(
                      tooltip: isMediaFileName(entry.name) ? 'NAS 在线播放' : '在线预览',
                      visualDensity: VisualDensity.compact,
                      onPressed: onTap,
                      icon: Icon(
                        isMediaFileName(entry.name)
                            ? Icons.play_circle_outline_rounded
                            : Icons.visibility_outlined,
                        size: 21,
                        color: isMediaFileName(entry.name)
                            ? theme.colorScheme.primary
                            : null,
                      ),
                    ),
                  if (onShare != null)
                    IconButton(
                      tooltip: '分享到小圈子 / 生成外链',
                      visualDensity: VisualDensity.compact,
                      onPressed: onShare,
                      icon: Icon(
                        Icons.ios_share_rounded,
                        size: 19,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  if (!entry.isDir)
                    IconButton(
                      tooltip: '下载到本地',
                      visualDensity: VisualDensity.compact,
                      onPressed: onDownload,
                      icon: const Icon(Icons.download_outlined, size: 20),
                    ),
                  if (!entry.protected)
                    PopupMenuButton<String>(
                      onSelected: (action) {
                        switch (action) {
                          case 'share':
                            onShare?.call();
                          case 'download':
                            onDownload();
                          case 'copy_url':
                            onCopyUrl();
                          case 'delete':
                            onDelete();
                        }
                      },
                      itemBuilder: (_) => [
                        if (onShare != null)
                          PopupMenuItem(
                            value: 'share',
                            child: ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                Icons.ios_share_rounded,
                                size: 18,
                                color: theme.colorScheme.primary,
                              ),
                              title: const Text('分享到小圈子 / 外链'),
                            ),
                          ),
                        if (!entry.isDir)
                          const PopupMenuItem(
                            value: 'download',
                            child: ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(Icons.download_outlined, size: 18),
                              title: Text('下载到本地'),
                            ),
                          ),
                        if (!entry.isDir)
                          const PopupMenuItem(
                            value: 'copy_url',
                            child: ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(Icons.link_rounded, size: 18),
                              title: Text('复制在线流地址'),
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

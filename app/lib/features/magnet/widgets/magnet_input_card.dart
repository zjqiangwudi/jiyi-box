import 'package:flutter/material.dart';

class MagnetInputCard extends StatelessWidget {
  const MagnetInputCard({
    super.key,
    required this.textController,
    required this.enabled,
    required this.isInspecting,
    required this.isSubmitting,
    required this.isNasMode,
    required this.downloadDir,
    required this.onPaste,
    required this.onInspect,
    required this.onDirectDownload,
    required this.onChangeDir,
    this.onBrowseDir,
    this.onOpenDirOs,
  });

  final TextEditingController textController;
  final bool enabled;
  final bool isInspecting;
  final bool isSubmitting;
  final bool isNasMode;
  final String downloadDir;
  final VoidCallback onPaste;
  final VoidCallback onInspect;
  final VoidCallback onDirectDownload;
  final VoidCallback onChangeDir;
  final VoidCallback? onBrowseDir;
  final VoidCallback? onOpenDirOs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isNasMode
              ? theme.colorScheme.primary.withValues(alpha: 0.45)
              : theme.colorScheme.outlineVariant,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: textController,
              enabled: enabled,
              minLines: 2,
              maxLines: 3,
              decoration: InputDecoration(
                hintText: isNasMode
                    ? '粘贴磁力链接，由 NAS 服务端后台离线下载（关机不断线）'
                    : '粘贴磁力链接（magnet:?xt=urn:btih:...）或 40 位 InfoHash',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                suffixIcon: IconButton(
                  tooltip: '从剪贴板粘贴',
                  onPressed: enabled ? onPaste : null,
                  icon: const Icon(Icons.content_paste_rounded),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: enabled ? onInspect : null,
                      icon: isInspecting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.manage_search_rounded),
                      label: Text(isInspecting ? '解析元数据中…' : '解析并勾选文件'),
                    ),
                    OutlinedButton.icon(
                      onPressed: enabled ? onDirectDownload : null,
                      icon: isSubmitting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              isNasMode
                                  ? Icons.cloud_download_outlined
                                  : Icons.download_rounded,
                            ),
                      label: Text(isNasMode ? '直接离线下载' : '直接全部下载'),
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    InkWell(
                      onTap: onChangeDir,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isNasMode ? Icons.dns_outlined : Icons.folder_outlined,
                              size: 16,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 6),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 220),
                              child: Text(
                                isNasMode
                                    ? 'NAS 离线目录 (downloads/)'
                                    : (downloadDir.isEmpty ? '正在定位目录…' : downloadDir),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (onBrowseDir != null)
                      IconButton(
                        tooltip: isNasMode ? '前往 NAS 离线下载目录' : '在应用内查看已下载目录',
                        visualDensity: VisualDensity.compact,
                        onPressed: onBrowseDir,
                        icon: const Icon(Icons.folder_open_outlined, size: 17),
                      ),
                    if (onOpenDirOs != null)
                      IconButton(
                        tooltip: '在资源管理器中打开',
                        visualDensity: VisualDensity.compact,
                        onPressed: onOpenDirOs,
                        icon: const Icon(Icons.launch_outlined, size: 17),
                      ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

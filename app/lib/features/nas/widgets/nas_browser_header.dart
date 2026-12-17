import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/utils/formatters.dart';
import '../nas_controller.dart';
import 'nas_entry_card.dart';

enum NasUploadKind { media, anyFiles, folder }

class NasAccountHeaderCard extends StatelessWidget {
  const NasAccountHeaderCard({
    super.key,
    required this.controller,
    required this.currentPath,
    required this.onUpload,
    required this.onDisconnect,
  });

  final NasController controller;
  final String currentPath;
  final ValueChanged<NasUploadKind> onUpload;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user = controller.currentUser;
    final cfg = controller.config;

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 17,
                  backgroundColor:
                      theme.colorScheme.primary.withValues(alpha: 0.14),
                  child: Icon(
                    controller.isJiyiAccount
                        ? Icons.verified_user_rounded
                        : Icons.dns_rounded,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          controller.displayAccountName,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (user?.admin == true)
                          NasSmallBadge(
                            label: '管理员',
                            color: theme.colorScheme.primary,
                          ),
                        NasSmallBadge(
                          label: controller.isJiyiAccount
                              ? '迹忆生态${(user?.instanceId.isNotEmpty ?? false) ? ' · ${user!.instanceId}' : ''}'
                              : '独立令牌',
                          color: Colors.green.shade700,
                        ),
                        if (controller.healthInfo?.isQbitBackend == true)
                          NasSmallBadge(
                            label:
                                'qBittorrent${controller.healthInfo?.qbitVersion != null ? ' ${controller.healthInfo!.qbitVersion}' : ''}',
                            color: Colors.indigo.shade700,
                          ),
                      ],
                    ),
                    Text(
                      '${cfg?.normalizedBaseUrl ?? ''} · v${controller.serverVersion}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              children: [
                PopupMenuButton<NasUploadKind>(
                  tooltip: '上传本地图片、视频或任意文件（默认不公开）',
                  onSelected: onUpload,
                  itemBuilder: (_) {
                    final targetHint = currentPath.isEmpty ||
                            currentPath == 'private' ||
                            currentPath.startsWith('private/')
                        ? '默认存至私密空间 · 不公开'
                        : '将存至当前目录 ($currentPath)';
                    return [
                      PopupMenuItem(
                        value: NasUploadKind.media,
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.perm_media_outlined,
                            size: 19,
                            color: theme.colorScheme.primary,
                          ),
                          title: const Text('上传图片 / 视频'),
                          subtitle: Text(
                            targetHint,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                      ),
                      PopupMenuItem(
                        value: NasUploadKind.anyFiles,
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.upload_file_outlined, size: 19),
                          title: const Text('上传任意本地文件'),
                          subtitle: Text(
                            targetHint,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                      ),
                      if (Platform.isWindows)
                        PopupMenuItem(
                          value: NasUploadKind.folder,
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.drive_folder_upload_outlined, size: 19),
                            title: const Text('上传整个文件夹'),
                            subtitle: Text(
                              targetHint,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                    ];
                  },
                  child: IgnorePointer(
                    child: FilledButton.tonalIcon(
                      onPressed: () {},
                      icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                      label: const Text('上传本地文件'),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: onDisconnect,
                  icon: const Icon(Icons.logout_rounded, size: 17),
                  label: const Text('退出'),
                  style: OutlinedButton.styleFrom(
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

class NasSelectionActionBar extends StatelessWidget {
  const NasSelectionActionBar({
    super.key,
    required this.selectedCount,
    required this.totalCount,
    required this.selectedBytes,
    required this.allSelected,
    required this.busy,
    required this.onCancel,
    required this.onToggleSelectAll,
    required this.onShareSelected,
    required this.onDeleteSelected,
  });

  final int selectedCount;
  final int totalCount;
  final int selectedBytes;
  final bool allSelected;
  final bool busy;
  final VoidCallback onCancel;
  final VoidCallback onToggleSelectAll;
  final VoidCallback onShareSelected;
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
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.tonalIcon(
                  onPressed: (!busy && selectedCount > 0) ? onShareSelected : null,
                  icon: const Icon(Icons.ios_share_rounded, size: 17),
                  label: Text('分享 ($selectedCount)'),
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

class NasBreadcrumbBar extends StatelessWidget {
  const NasBreadcrumbBar({
    super.key,
    required this.currentPath,
    required this.crumbs,
    required this.hasDeletableEntries,
    required this.onGoUp,
    required this.onGoRoot,
    required this.onSelectPath,
    required this.onCreateFolder,
    required this.onEnterSelectionMode,
    required this.onRefresh,
  });

  final String currentPath;
  final List<(String, String)> crumbs;
  final bool hasDeletableEntries;
  final VoidCallback onGoUp;
  final VoidCallback onGoRoot;
  final ValueChanged<String> onSelectPath;
  final VoidCallback onCreateFolder;
  final VoidCallback onEnterSelectionMode;
  final VoidCallback onRefresh;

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
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: [
            IconButton(
              tooltip: '返回上级目录',
              visualDensity: VisualDensity.compact,
              onPressed: currentPath.isNotEmpty ? onGoUp : null,
              icon: const Icon(Icons.arrow_upward_rounded, size: 20),
            ),
            IconButton(
              tooltip: '回到 NAS 根目录',
              visualDensity: VisualDensity.compact,
              onPressed: currentPath.isNotEmpty ? onGoRoot : null,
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
                            : () => onSelectPath(crumbs[i].$2),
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
            if (currentPath.isNotEmpty)
              IconButton(
                tooltip: '新建文件夹',
                visualDensity: VisualDensity.compact,
                onPressed: onCreateFolder,
                icon: const Icon(Icons.create_new_folder_outlined, size: 20),
              ),
            if (hasDeletableEntries)
              IconButton(
                tooltip: '批量多选删除',
                visualDensity: VisualDensity.compact,
                onPressed: onEnterSelectionMode,
                icon: const Icon(Icons.checklist_rounded, size: 20),
              ),
            IconButton(
              tooltip: '刷新目录',
              visualDensity: VisualDensity.compact,
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}

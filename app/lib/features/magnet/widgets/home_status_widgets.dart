import 'package:flutter/material.dart';

import '../../nas/nas_controller.dart';
import '../magnet_controller.dart';

class NasStatusPill extends StatelessWidget {
  const NasStatusPill({
    super.key,
    required this.nasController,
    required this.onTap,
  });

  final NasController nasController;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final connected = nasController.isConnected;
    final color = connected
        ? Colors.teal.shade700
        : Theme.of(context).colorScheme.onSurfaceVariant;
    final label = connected ? 'NAS · ${nasController.displayAccountName}' : '连接 NAS';

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: connected ? 0.13 : 0.08),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              connected ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
              size: 14,
              color: color,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class EngineStatusBadge extends StatelessWidget {
  const EngineStatusBadge({super.key, required this.controller});
  final MagnetController controller;

  @override
  Widget build(BuildContext context) {
    final (color, label) = switch (controller.bootState) {
      EngineBootState.starting => (Colors.amber.shade700, '本机引擎启动中…'),
      EngineBootState.ready => (Colors.green.shade700, '本机 :${controller.enginePort}'),
      EngineBootState.failed => (Theme.of(context).colorScheme.error, '本机引擎异常'),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ),
    );
  }
}

class EngineErrorBanner extends StatelessWidget {
  const EngineErrorBanner({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.errorContainer;
    final onColor = Theme.of(context).colorScheme.onErrorContainer;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: onColor),
          const SizedBox(width: 10),
          Expanded(
            child: Text(message, style: TextStyle(color: onColor, fontSize: 13)),
          ),
          TextButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }
}

class EmptyTaskPlaceholder extends StatelessWidget {
  const EmptyTaskPlaceholder({
    super.key,
    required this.hasAnyTask,
    required this.isNasMode,
  });

  final bool hasAnyTask;
  final bool isNasMode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isNasMode ? Icons.dns_outlined : Icons.cloud_download_outlined,
            size: 52,
            color: theme.colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Text(
            hasAnyTask
                ? '当前筛选下没有任务'
                : (isNasMode
                    ? '粘贴磁力链接，由 NAS 服务端后台离线下载'
                    : '粘贴一条磁力链接，立即解析文件并下载到本地'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (!hasAnyTask) ...[
            const SizedBox(height: 6),
            Text(
              isNasMode
                  ? '客户端退出后 NAS 仍持续下载，音视频随时在线边下边播'
                  : '支持先预览文件清单与大小，再按需勾选下载',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

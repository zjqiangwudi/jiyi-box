import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/engine/nas_api.dart';
import '../../core/models/share_models.dart';
import '../../core/utils/formatters.dart';
import '../nas/nas_controller.dart';
import '../preview/image_viewer_page.dart';
import '../preview/media_player_page.dart';
import '../preview/text_viewer_page.dart';
import 'create_share_dialog.dart';

class ShareDetailPage extends StatefulWidget {
  const ShareDetailPage({
    super.key,
    required this.nasController,
    required this.initialShare,
    required this.localDownloadRoot,
    this.onOpenNasFolder,
    this.onOpenLocalFolder,
  });

  final NasController nasController;
  final CircleShare initialShare;
  final String localDownloadRoot;
  final ValueChanged<String>? onOpenNasFolder;
  final ValueChanged<String>? onOpenLocalFolder;

  @override
  State<ShareDetailPage> createState() => _ShareDetailPageState();
}

class _ShareDetailPageState extends State<ShareDetailPage> {
  late CircleShare _share;
  bool _loading = false;
  bool _savingToNas = false;
  bool _changed = false;

  NasApiClient? get _api => widget.nasController.api;

  bool get _canManage =>
      _share.isOwner || (widget.nasController.currentUser?.admin ?? false);

  bool get _canSave => _share.allowDownload || _canManage;

  @override
  void initState() {
    super.initState();
    _share = widget.initialShare;
    _refresh();
  }

  Future<void> _refresh() async {
    final api = _api;
    if (api == null) return;
    setState(() => _loading = true);
    try {
      final fresh = await api.getShareDetail(_share.id);
      if (!mounted) return;
      setState(() {
        _share = fresh;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _showToast(e.toString(), isError: true);
    }
  }

  void _showToast(String msg, {bool isError = false, SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? Theme.of(context).colorScheme.error : null,
        action: action,
      ),
    );
  }

  void _previewItem(ShareItem item) {
    final api = _api;
    if (api == null) return;
    if (item.isMedia) {
      final mediaItems = _share.items.where((it) => it.isMedia).toList();
      final initialIdx = mediaItems.indexWhere((it) => it.id == item.id);
      final sources = mediaItems
          .map(
            (it) => MediaSourceItem(
              title: p.basename(it.name),
              uri: api.buildShareItemStreamUrl(_share.id, it.id),
              isAudio: it.isAudio,
              isStreaming: true,
              sourceLabel: '小圈子在线',
            ),
          )
          .toList();
      final subs = _share.items
          .where((it) => isSubtitleFileName(it.name))
          .map(
            (it) => ExternalSubtitleOption(
              label: p.basename(it.name),
              uri: api.buildShareItemStreamUrl(_share.id, it.id),
            ),
          )
          .toList();
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MediaPlayerPage(
            items: sources,
            initialIndex: initialIdx < 0 ? 0 : initialIdx,
            externalSubtitles: subs,
          ),
        ),
      );
      return;
    }

    if (item.isImage) {
      final imageItems = _share.items.where((it) => it.isImage).toList();
      final initialIdx = imageItems.indexWhere((it) => it.id == item.id);
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ImageViewerPage(
            imagePaths: imageItems
                .map((it) => api.buildShareItemStreamUrl(_share.id, it.id))
                .toList(),
            titles: imageItems.map((it) => p.basename(it.name)).toList(),
            initialIndex: initialIdx < 0 ? 0 : initialIdx,
          ),
        ),
      );
      return;
    }

    if (item.isText) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => TextViewerPage(
            displayTitle: p.basename(item.name),
            remoteLoader: (offset, limit) => api.readShareItemText(
              _share.id,
              item.id,
              offset: offset,
              limit: limit,
            ),
          ),
        ),
      );
      return;
    }

    if (_canSave) {
      _downloadItemsToLocal([item]);
    } else {
      _showToast('此文件类型暂不支持在线预览，且分享者已关闭下载权限');
    }
  }

  Future<void> _saveToNas({List<int> itemIds = const []}) async {
    final api = _api;
    if (api == null) return;
    setState(() => _savingToNas = true);
    try {
      final res = await api.saveShareToNas(_share.id, itemIds: itemIds);
      if (!mounted) return;
      _changed = true;
      setState(() => _savingToNas = false);
      _showToast(
        '已转存 ${res.savedCount} 个文件到 NAS：${res.savedDir}',
        action: widget.onOpenNasFolder == null
            ? null
            : SnackBarAction(
                label: '去查看',
                onPressed: () {
                  Navigator.of(context).pop(true);
                  widget.onOpenNasFolder!(res.savedDir);
                },
              ),
      );
      await _refresh();
    } catch (e) {
      if (!mounted) return;
      setState(() => _savingToNas = false);
      _showToast(e.toString(), isError: true);
    }
  }

  Future<void> _downloadItemsToLocal(List<ShareItem> items) async {
    final api = _api;
    if (api == null || items.isEmpty) return;
    final folderName = _sanitizeLocalSegment(_share.title);
    final saveDir = Directory(p.join(widget.localDownloadRoot, '圈子保存', folderName));
    await saveDir.create(recursive: true);
    if (!mounted) return;

    final result = await showDialog<_LocalSaveBatchResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ShareLocalDownloadDialog(
        api: api,
        shareId: _share.id,
        items: items,
        destDir: saveDir.path,
      ),
    );
    if (!mounted || result == null) return;
    if (result.cancelled) {
      _showToast('已取消保存到本机');
    } else if (result.failed == 0) {
      _showToast(
        '已保存 ${result.succeeded} 个文件到本机：圈子保存/$folderName',
        action: widget.onOpenLocalFolder == null
            ? null
            : SnackBarAction(
                label: '去查看',
                onPressed: () {
                  Navigator.of(context).pop(_changed);
                  widget.onOpenLocalFolder!(saveDir.path);
                },
              ),
      );
    } else {
      _showToast(
        '保存完成：成功 ${result.succeeded}，失败 ${result.failed}',
        isError: true,
      );
    }
  }

  Future<void> _handleEdit() async {
    final api = _api;
    if (api == null) return;
    final updated = await showEditShareDialog(
      context,
      api: api,
      share: _share,
    );
    if (updated != null && mounted) {
      _changed = true;
      setState(() => _share = updated);
      _showToast('已更新分享规则');
    }
  }

  Future<void> _handleToggleRevoke() async {
    final api = _api;
    if (api == null) return;
    final nextRevoked = !_share.revoked;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(nextRevoked ? '撤回此分享' : '恢复此分享'),
        content: Text(
          nextRevoked
              ? '撤回后，小圈子成员和已发出的外链都将立即无法访问（不会删除 NAS 原始文件）。'
              : '恢复后，小圈子成员与外链可重新按规则访问此分享。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(nextRevoked ? '确认撤回' : '恢复分享'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final updated = await api.updateShare(_share.id, revoked: nextRevoked);
      if (!mounted) return;
      _changed = true;
      setState(() => _share = updated);
      _showToast(nextRevoked ? '已撤回分享' : '已恢复分享');
    } catch (e) {
      _showToast(e.toString(), isError: true);
    }
  }

  Future<void> _handleDeleteRecord() async {
    final api = _api;
    if (api == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除分享记录'),
        content: const Text('确定删除这条分享记录吗？（仅移除分享链接与动态卡片，绝不会删除 NAS 里的原始文件）'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            child: const Text('删除记录'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await api.deleteShare(_share.id);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      _showToast(e.toString(), isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final baseUrl = _api?.baseUrl ?? '';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('分享详情'),
          actions: [
            if (_share.hasPublicLink)
              IconButton(
                tooltip: '分享外链与提取码',
                onPressed: () => showShareResultDialog(
                  context,
                  share: _share,
                  baseUrl: baseUrl,
                ),
                icon: const Icon(Icons.link_rounded),
              ),
            if (_canManage)
              PopupMenuButton<String>(
                onSelected: (action) {
                  switch (action) {
                    case 'edit':
                      _handleEdit();
                    case 'revoke':
                      _handleToggleRevoke();
                    case 'delete':
                      _handleDeleteRecord();
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'edit',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.tune_rounded, size: 18),
                      title: Text('编辑分享规则'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'revoke',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        _share.revoked ? Icons.restore_rounded : Icons.block_rounded,
                        size: 18,
                      ),
                      title: Text(_share.revoked ? '恢复分享' : '撤回分享'),
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'delete',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.delete_outline, size: 18, color: Colors.red),
                      title: Text('删除记录', style: TextStyle(color: Colors.red)),
                    ),
                  ),
                ],
              ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  Card(
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(color: theme.colorScheme.outlineVariant),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CircleAvatar(
                                backgroundColor:
                                    theme.colorScheme.primary.withValues(alpha: 0.14),
                                foregroundColor: theme.colorScheme.primary,
                                child: Text(
                                  _share.ownerName.isNotEmpty
                                      ? _share.ownerName.substring(0, 1).toUpperCase()
                                      : '友',
                                  style: const TextStyle(fontWeight: FontWeight.w700),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _share.title,
                                      style: theme.textTheme.titleMedium?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      '由 ${_share.ownerName} 分享 · ${formatTimestamp(_share.createdDateTime)} · 浏览 ${_share.viewCount} · 转存 ${_share.saveCount}',
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              _TagPill(
                                label: _share.visibilityLabel,
                                color: theme.colorScheme.primary,
                              ),
                              _TagPill(
                                label: _share.allowDownload ? '可预览与保存' : '仅在线预览',
                                color: _share.allowDownload
                                    ? Colors.teal.shade700
                                    : Colors.amber.shade800,
                              ),
                              _TagPill(
                                label: _share.expirySummary,
                                color: _share.isActive
                                    ? Colors.blueGrey.shade700
                                    : theme.colorScheme.error,
                              ),
                              if (_share.hasPasscode)
                                _TagPill(
                                  label: (_share.passcode != null &&
                                          _share.passcode!.isNotEmpty)
                                      ? '提取码 ${_share.passcode}'
                                      : '需提取码',
                                  color: Colors.deepPurple.shade600,
                                ),
                            ],
                          ),
                          if (_share.note.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF4F7F5),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(_share.note, style: theme.textTheme.bodyMedium),
                            ),
                          ],
                          if (_share.sourceMagnet.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: theme.colorScheme.outlineVariant,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.bolt_rounded,
                                    size: 18,
                                    color: theme.colorScheme.primary,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      _share.sourceMagnet,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () {
                                      Clipboard.setData(
                                        ClipboardData(text: _share.sourceMagnet),
                                      );
                                      _showToast('已复制原磁力链接');
                                    },
                                    child: const Text('复制磁力'),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (_canSave)
                                FilledButton.icon(
                                  onPressed: _savingToNas ? null : () => _saveToNas(),
                                  icon: _savingToNas
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Icon(Icons.drive_file_move_outlined, size: 18),
                                  label: const Text('一键转存到 NAS'),
                                ),
                              if (_canSave)
                                FilledButton.tonalIcon(
                                  onPressed: () => _downloadItemsToLocal(_share.items),
                                  icon: const Icon(Icons.download_rounded, size: 18),
                                  label: Text(
                                    _share.items.length > 1
                                        ? '全部保存到本机 (${_share.items.length})'
                                        : '保存到本机',
                                  ),
                                ),
                              if (_share.hasPublicLink)
                                OutlinedButton.icon(
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(
                                        text: _share.buildCopyMessage(baseUrl),
                                      ),
                                    );
                                    _showToast('已复制分享文案与网页外链');
                                  },
                                  icon: const Icon(Icons.copy_all_rounded, size: 17),
                                  label: const Text('复制分享外链'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '文件清单（${_share.items.length} 个 · ${formatBytes(_share.totalBytes)}）',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (_loading)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final item in _share.items) ...[
                    Card(
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(color: theme.colorScheme.outlineVariant),
                      ),
                      child: ListTile(
                        onTap: () => _previewItem(item),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        leading: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withValues(alpha: 0.11),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            iconForFileName(item.name),
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        title: Text(
                          item.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          '${formatBytes(item.sizeBytes)} · ${item.isMedia ? '点击在线播放' : (item.isPreviewable ? '点击在线预览' : item.mimeType)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (item.isPreviewable)
                              IconButton(
                                tooltip: item.isMedia ? '在线播放' : '在线预览',
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _previewItem(item),
                                icon: Icon(
                                  item.isMedia
                                      ? Icons.play_circle_outline_rounded
                                      : Icons.visibility_outlined,
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            if (_canSave)
                              IconButton(
                                tooltip: '保存到本机',
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _downloadItemsToLocal([item]),
                                icon: const Icon(Icons.download_outlined, size: 20),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TagPill extends StatelessWidget {
  const _TagPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.11),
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

String _sanitizeLocalSegment(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[\\/:*?"<>|\x00]'), '_').trim();
  if (cleaned.isEmpty) return '圈子资源';
  return cleaned.length > 50 ? cleaned.substring(0, 50) : cleaned;
}

class _LocalSaveBatchResult {
  final int succeeded;
  final int failed;
  final bool cancelled;

  const _LocalSaveBatchResult({
    required this.succeeded,
    required this.failed,
    required this.cancelled,
  });
}

class _ShareLocalDownloadDialog extends StatefulWidget {
  const _ShareLocalDownloadDialog({
    required this.api,
    required this.shareId,
    required this.items,
    required this.destDir,
  });

  final NasApiClient api;
  final String shareId;
  final List<ShareItem> items;
  final String destDir;

  @override
  State<_ShareLocalDownloadDialog> createState() => _ShareLocalDownloadDialogState();
}

class _ShareLocalDownloadDialogState extends State<_ShareLocalDownloadDialog> {
  final CancelToken _cancelToken = CancelToken();
  int _idx = 0;
  int _received = 0;
  int _total = 0;
  int _succeeded = 0;
  int _failed = 0;
  bool _cancelling = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    try {
      for (var i = 0; i < widget.items.length; i++) {
        if (_cancelToken.isCancelled) break;
        final item = widget.items[i];
        final baseName = _sanitizeLocalSegment(p.basename(item.name));
        var savePath = p.join(widget.destDir, baseName);
        if (File(savePath).existsSync()) {
          final ext = p.extension(baseName);
          final stem = p.basenameWithoutExtension(baseName);
          savePath = p.join(
            widget.destDir,
            '${stem}_${DateTime.now().millisecondsSinceEpoch}$ext',
          );
        }
        if (!mounted) return;
        setState(() {
          _idx = i;
          _received = 0;
          _total = item.sizeBytes;
        });

        try {
          await widget.api.downloadShareItemToLocal(
            widget.shareId,
            item.id,
            savePath,
            cancelToken: _cancelToken,
            onProgress: (r, t) {
              if (!mounted) return;
              setState(() {
                _received = r;
                if (t > 0) _total = t;
              });
            },
          );
          _succeeded++;
        } catch (_) {
          try {
            final f = File(savePath);
            if (await f.exists()) await f.delete();
          } catch (_) {}
          if (_cancelToken.isCancelled) break;
          _failed++;
        }
      }
    } finally {
      if (mounted) {
        Navigator.of(context).pop(
          _LocalSaveBatchResult(
            succeeded: _succeeded,
            failed: _failed,
            cancelled: _cancelToken.isCancelled,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = widget.items[_idx.clamp(0, widget.items.length - 1)];
    final progress = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : 0.0;

    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(
          widget.items.length > 1
              ? '保存到本机（${_idx + 1}/${widget.items.length}）'
              : '保存到本机',
        ),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                p.basename(current.name),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: _total > 0 ? progress : null,
                minHeight: 7,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${formatBytes(_received)} / ${formatBytes(_total)}',
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    '${(progress * 100).toStringAsFixed(1)}%',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _cancelling
                ? null
                : () {
                    setState(() => _cancelling = true);
                    _cancelToken.cancel('用户取消');
                  },
            child: Text(_cancelling ? '正在取消…' : '取消'),
          ),
        ],
      ),
    );
  }
}

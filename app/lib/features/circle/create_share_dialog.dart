import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/engine/nas_api.dart';
import '../../core/models/share_models.dart';
import '../../core/utils/formatters.dart';

const _expiryChoices = <(String, int?)>[
  ('永久', null),
  ('1 天', 24),
  ('7 天', 24 * 7),
  ('30 天', 24 * 30),
];

/// Opens the custom share creation modal for one or more NAS `rel_path`s (files or folders).
/// Returns the created [CircleShare] when confirmed, or `null` if cancelled.
Future<CircleShare?> showCreateShareDialog(
  BuildContext context, {
  required NasApiClient api,
  required List<String> paths,
  String? suggestedTitle,
  String? sourceMagnet,
  VoidCallback? onOpenCircleTab,
}) async {
  if (paths.isEmpty) return null;
  final created = await showDialog<CircleShare>(
    context: context,
    builder: (_) => _ShareEditorDialog(
      api: api,
      paths: paths,
      suggestedTitle: suggestedTitle,
      sourceMagnet: sourceMagnet,
    ),
  );
  if (created != null && context.mounted) {
    await showShareResultDialog(
      context,
      share: created,
      baseUrl: api.baseUrl,
      onOpenCircleTab: onOpenCircleTab,
    );
  }
  return created;
}

/// Opens the edit-rules dialog for an existing share (owner or admin only).
Future<CircleShare?> showEditShareDialog(
  BuildContext context, {
  required NasApiClient api,
  required CircleShare share,
}) {
  return showDialog<CircleShare>(
    context: context,
    builder: (_) => _ShareEditorDialog(
      api: api,
      existingShare: share,
    ),
  );
}

/// Displays a summary sheet/dialog right after creating (or when tapping "分享链接") so the user
/// can copy the formatted WeChat share text, direct URL, or extraction code with one tap.
Future<void> showShareResultDialog(
  BuildContext context, {
  required CircleShare share,
  required String baseUrl,
  VoidCallback? onOpenCircleTab,
}) {
  final fullUrl = share.buildFullWebUrl(baseUrl);
  final copyMsg = share.buildCopyMessage(baseUrl);
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      return AlertDialog(
        title: Row(
          children: [
            Icon(Icons.check_circle_rounded, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            const Expanded(child: Text('分享已生成')),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                share.title,
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _ResultChip(label: share.visibilityLabel, color: theme.colorScheme.primary),
                  _ResultChip(
                    label: share.allowDownload ? '允许保存下载' : '仅在线预览',
                    color: share.allowDownload ? Colors.teal.shade700 : Colors.amber.shade800,
                  ),
                  _ResultChip(label: share.expirySummary, color: Colors.blueGrey.shade700),
                  _ResultChip(
                    label: '${share.itemCount} 个文件 · ${formatBytes(share.totalBytes)}',
                    color: Colors.blueGrey.shade700,
                  ),
                ],
              ),
              if (share.hasPublicLink) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF4F7F5),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: theme.colorScheme.outlineVariant),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '网页预览外链（朋友免装 App 浏览器直开）',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        fullUrl,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (share.hasPasscode &&
                          share.passcode != null &&
                          share.passcode!.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Text(
                              '提取码：',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            SelectableText(
                              share.passcode!,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                                letterSpacing: 1.4,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ] else ...[
                const SizedBox(height: 12),
                Text(
                  '已发布到「小圈子」，登录同一《迹忆》生态的圈内好友可在「小圈子」直接预览${share.allowDownload ? '与一键保存' : ''}。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (onOpenCircleTab != null && share.isInCircle)
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                onOpenCircleTab();
              },
              child: const Text('去小圈子查看'),
            ),
          if (share.hasPublicLink)
            OutlinedButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: fullUrl));
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('已复制网页外链')),
                );
              },
              icon: const Icon(Icons.link_rounded, size: 17),
              label: const Text('复制链接'),
            ),
          if (share.hasPublicLink)
            FilledButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: copyMsg));
                Navigator.of(ctx).pop();
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已复制完整分享文案（含链接与提取码）')),
                );
              },
              icon: const Icon(Icons.copy_all_rounded, size: 17),
              label: const Text('复制分享文案'),
            )
          else
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('完成'),
            ),
        ],
      );
    },
  );
}

class _ResultChip extends StatelessWidget {
  const _ResultChip({required this.label, required this.color});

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

class _ShareEditorDialog extends StatefulWidget {
  const _ShareEditorDialog({
    required this.api,
    this.paths = const [],
    this.suggestedTitle,
    this.sourceMagnet,
    this.existingShare,
  });

  final NasApiClient api;
  final List<String> paths;
  final String? suggestedTitle;
  final String? sourceMagnet;
  final CircleShare? existingShare;

  bool get isEdit => existingShare != null;

  @override
  State<_ShareEditorDialog> createState() => _ShareEditorDialogState();
}

class _ShareEditorDialogState extends State<_ShareEditorDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _noteCtrl;
  late final TextEditingController _passcodeCtrl;
  late String _visibility;
  late bool _allowDownload;
  late bool _includeMagnet;
  int? _expiresInHours;
  bool _changeExpiry = false;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingShare;
    if (existing != null) {
      _titleCtrl = TextEditingController(text: existing.title);
      _noteCtrl = TextEditingController(text: existing.note);
      _passcodeCtrl = TextEditingController(text: existing.passcode ?? '');
      _visibility = existing.visibility;
      _allowDownload = existing.allowDownload;
      _includeMagnet = existing.sourceMagnet.isNotEmpty;
    } else {
      final fallbackTitle = widget.suggestedTitle?.trim().isNotEmpty == true
          ? widget.suggestedTitle!.trim()
          : _inferDefaultTitle(widget.paths);
      _titleCtrl = TextEditingController(text: fallbackTitle);
      _noteCtrl = TextEditingController();
      _passcodeCtrl = TextEditingController();
      _visibility = 'both';
      _allowDownload = true;
      _includeMagnet = (widget.sourceMagnet?.trim().isNotEmpty ?? false);
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _noteCtrl.dispose();
    _passcodeCtrl.dispose();
    super.dispose();
  }

  String _inferDefaultTitle(List<String> paths) {
    if (paths.isEmpty) return '新建分享';
    final first = paths.first.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
    final base = first.contains('/') ? first.substring(first.lastIndexOf('/') + 1) : first;
    if (paths.length == 1) return base;
    return '$base 等 ${paths.length} 项';
  }

  void _generateRandomCode() {
    const chars = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
    final rng = Random.secure();
    final code = List.generate(4, (_) => chars[rng.nextInt(chars.length)]).join();
    setState(() => _passcodeCtrl.text = code);
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final magnet = widget.isEdit
          ? (_includeMagnet ? widget.existingShare!.sourceMagnet : '')
          : (_includeMagnet ? (widget.sourceMagnet ?? '') : '');
      final CircleShare result;
      if (widget.isEdit) {
        result = await widget.api.updateShare(
          widget.existingShare!.id,
          title: _titleCtrl.text.trim(),
          note: _noteCtrl.text.trim(),
          visibility: _visibility,
          allowDownload: _allowDownload,
          passcode: _visibility == 'circle' ? '' : _passcodeCtrl.text.trim(),
          sourceMagnet: magnet,
          expiresInHours: _changeExpiry ? (_expiresInHours ?? 0) : null,
        );
      } else {
        result = await widget.api.createShare(
          paths: widget.paths,
          title: _titleCtrl.text.trim(),
          note: _noteCtrl.text.trim(),
          visibility: _visibility,
          allowDownload: _allowDownload,
          passcode: _visibility == 'circle' ? '' : _passcodeCtrl.text.trim(),
          sourceMagnet: magnet,
          expiresInHours: _expiresInHours,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final showLinkOptions = _visibility != 'circle';
    final hasMagnetSource = widget.isEdit
        ? widget.existingShare!.sourceMagnet.isNotEmpty
        : (widget.sourceMagnet?.trim().isNotEmpty ?? false);

    return AlertDialog(
      title: Row(
        children: [
          Icon(
            widget.isEdit ? Icons.tune_rounded : Icons.ios_share_rounded,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(widget.isEdit ? '编辑分享规则' : '自定义分享'),
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!widget.isEdit) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    widget.paths.length == 1
                        ? '已选资源：${widget.paths.first}'
                        : '已选 ${widget.paths.length} 个文件/文件夹（文件夹将自动展开为合集）',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface,
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(height: 14),
              ],
              TextField(
                controller: _titleCtrl,
                enabled: !_submitting,
                decoration: const InputDecoration(
                  labelText: '分享标题',
                  hintText: '给这份分享起个名字',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _noteCtrl,
                enabled: !_submitting,
                minLines: 2,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: '附言说明（选填）',
                  hintText: '例如：周末拍的 4K 视频，可以直接在线看',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '分享去向',
                style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(
                    value: 'both',
                    label: Text('圈子+外链'),
                    icon: Icon(Icons.public_rounded, size: 16),
                  ),
                  ButtonSegment(
                    value: 'circle',
                    label: Text('仅小圈子'),
                    icon: Icon(Icons.groups_outlined, size: 16),
                  ),
                  ButtonSegment(
                    value: 'link',
                    label: Text('仅外链'),
                    icon: Icon(Icons.link_rounded, size: 16),
                  ),
                ],
                selected: {_visibility},
                showSelectedIcon: false,
                onSelectionChanged: _submitting
                    ? null
                    : (v) => setState(() => _visibility = v.first),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('允许对方保存与下载'),
                subtitle: Text(
                  _allowDownload
                      ? '可在线预览，也可一键转存到 NAS 或下载到本地'
                      : '仅限在线播放/查看，隐藏并拦截下载与转存',
                  style: theme.textTheme.bodySmall,
                ),
                value: _allowDownload,
                onChanged: _submitting ? null : (v) => setState(() => _allowDownload = v),
              ),
              if (showLinkOptions) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _passcodeCtrl,
                        enabled: !_submitting,
                        maxLength: 16,
                        decoration: const InputDecoration(
                          labelText: '外链提取码（留空则免密打开）',
                          hintText: '例如 4~6 位数字或字母',
                          counterText: '',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _submitting ? null : _generateRandomCode,
                      child: const Text('随机码'),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              Row(
                children: [
                  Text(
                    widget.isEdit ? '重设有效期' : '有效期',
                    style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (widget.isEdit) ...[
                    const SizedBox(width: 8),
                    Text(
                      '当前：${widget.existingShare!.expirySummary}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (widget.isEdit)
                    ChoiceChip(
                      label: const Text('保持不变'),
                      selected: !_changeExpiry,
                      onSelected: _submitting
                          ? null
                          : (_) => setState(() => _changeExpiry = false),
                    ),
                  for (final (label, hours) in _expiryChoices)
                    ChoiceChip(
                      label: Text(label),
                      selected: (!widget.isEdit || _changeExpiry) &&
                          _expiresInHours == hours,
                      onSelected: _submitting
                          ? null
                          : (_) => setState(() {
                                _changeExpiry = true;
                                _expiresInHours = hours;
                              }),
                    ),
                ],
              ),
              if (hasMagnetSource) ...[
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('同时附上原磁力链接'),
                  subtitle: const Text('方便习惯自行下载大文件的朋友直接复制'),
                  value: _includeMagnet,
                  onChanged: _submitting
                      ? null
                      : (v) => setState(() => _includeMagnet = v ?? false),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _submitting ? null : _submit,
          icon: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : Icon(widget.isEdit ? Icons.save_outlined : Icons.send_rounded, size: 17),
          label: Text(widget.isEdit ? '保存设置' : '发布分享'),
        ),
      ],
    );
  }
}

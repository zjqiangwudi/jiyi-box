import 'dart:io';

import 'package:file_selector_windows/file_selector_windows.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models/share_models.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/local_opener.dart';
import '../nas/nas_controller.dart';
import '../nas/nas_transfer_dialog.dart';
import 'create_share_dialog.dart';
import 'share_detail_page.dart';

class CirclePage extends StatefulWidget {
  const CirclePage({
    super.key,
    required this.nasController,
    required this.localDownloadRoot,
    required this.onOpenNasSpace,
    this.onOpenNasFolder,
    this.onOpenLocalFolder,
  });

  final NasController nasController;
  final String localDownloadRoot;
  final VoidCallback onOpenNasSpace;
  final ValueChanged<String>? onOpenNasFolder;
  final ValueChanged<String>? onOpenLocalFolder;

  @override
  State<CirclePage> createState() => _CirclePageState();
}

class _CirclePageState extends State<CirclePage> {
  final TextEditingController _searchCtrl = TextEditingController();
  bool _mineOnly = false;
  String _mediaFilter = 'all';
  List<CircleShare> _shares = const [];
  bool _loading = false;
  String? _error;
  bool _wasConnected = false;
  bool _creatingInvite = false;

  NasController get _nas => widget.nasController;

  static const _mediaFilters = <(String, String)>[
    ('all', '全部'),
    ('video', '视频'),
    ('audio', '音频'),
    ('image', '图片'),
    ('text', '文本'),
  ];

  @override
  void initState() {
    super.initState();
    _wasConnected = _nas.isConnected;
    _nas.addListener(_onNasChanged);
    if (_nas.isConnected) {
      _loadFeed();
    }
  }

  @override
  void dispose() {
    _nas.removeListener(_onNasChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onNasChanged() {
    if (!mounted) return;
    final nowConnected = _nas.isConnected;
    if (nowConnected && !_wasConnected) {
      _wasConnected = true;
      _loadFeed();
    } else if (!nowConnected && _wasConnected) {
      _wasConnected = false;
      setState(() {
        _shares = const [];
        _error = null;
      });
    }
  }

  void _showToast(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? Theme.of(context).colorScheme.error : null,
      ),
    );
  }

  Future<void> _loadFeed() async {
    final api = _nas.api;
    if (api == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await api.listCircleFeed(
        query: _searchCtrl.text,
        mediaType: _mediaFilter,
        mine: _mineOnly,
      );
      if (!mounted) return;
      setState(() {
        _shares = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _handleGenerateInvite() async {
    final api = _nas.api;
    if (api == null) return;
    setState(() => _creatingInvite = true);
    try {
      final invite = await api.createJiyiInvite();
      if (!mounted) return;
      setState(() => _creatingInvite = false);
      final nasAddr = api.baseUrl;
      final copyText = '【迹忆小圈子邀请】\n'
          '在《迹忆磁匣》切换到「NAS 空间 → 邀请注册」：\n'
          'NAS 地址：$nasAddr\n'
          '邀请码：${invite.code}\n'
          '（${invite.days} 天内有效，注册后可同时登录《迹忆》与《迹忆磁匣》小圈子）';
      await showDialog<void>(
        context: context,
        builder: (ctx) {
          final theme = Theme.of(ctx);
          return AlertDialog(
            title: Row(
              children: [
                Icon(Icons.person_add_alt_1_rounded, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                const Text('小圈子邀请码已生成'),
              ],
            ),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '此邀请码由你的《迹忆》主服务签发，${invite.days} 天内有效（可用 ${invite.uses} 次）。好友注册后自动成为同一圈子成员。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF4F7F5),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: theme.colorScheme.outlineVariant),
                    ),
                    child: SelectableText(
                      invite.code,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: invite.code));
                  _showToast('已复制邀请码');
                },
                child: const Text('仅复制邀请码'),
              ),
              FilledButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: copyText));
                  Navigator.of(ctx).pop();
                  _showToast('已复制完整邀请文案（含 NAS 地址与邀请码）');
                },
                icon: const Icon(Icons.copy_all_rounded, size: 17),
                label: const Text('复制邀请文案'),
              ),
            ],
          );
        },
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _creatingInvite = false);
      _showToast(e.toString(), isError: true);
    }
  }

  Future<void> _uploadLocalFilesPrivate({required bool mediaOnly}) async {
    final api = _nas.api;
    if (api == null) return;
    List<String> pickedPaths = const [];
    try {
      if (Platform.isWindows) {
        final files = await FileSelectorWindows().openFiles(
          confirmButtonText: mediaOnly ? '上传图片 / 视频（默认不公开）' : '上传本地文件（默认不公开）',
        );
        pickedPaths = files.map((f) => f.path).where((p) => p.isNotEmpty).toList();
      } else if (Platform.isAndroid) {
        pickedPaths = await LocalOpener.pickFilesOnAndroid(mediaOnly: mediaOnly);
      }
    } catch (e) {
      _showToast('选择本地文件失败：$e', isError: true);
      return;
    }
    if (pickedPaths.isEmpty || !mounted) return;
    final result = await showNasUploadDialog(
      context,
      api: api,
      localPaths: pickedPaths,
      targetDir: 'private',
      cleanupLocalFilesAfter: Platform.isAndroid,
    );
    if (result == null || !mounted || result.cancelled) return;
    if (result.succeeded <= 0) {
      _showToast(result.lastError ?? '上传失败', isError: true);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已上传 ${result.succeeded} 个文件到我的私密空间（默认不公开）'),
        action: widget.onOpenNasFolder != null
            ? SnackBarAction(
                label: '查看私密空间',
                onPressed: () => widget.onOpenNasFolder!('private'),
              )
            : null,
      ),
    );
  }

  Future<void> _openDetail(CircleShare share) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ShareDetailPage(
          nasController: _nas,
          initialShare: share,
          localDownloadRoot: widget.localDownloadRoot,
          onOpenNasFolder: widget.onOpenNasFolder,
          onOpenLocalFolder: widget.onOpenLocalFolder,
        ),
      ),
    );
    if (changed == true && mounted) {
      _loadFeed();
    }
  }

  Future<void> _quickEdit(CircleShare share) async {
    final api = _nas.api;
    if (api == null) return;
    final updated = await showEditShareDialog(
      context,
      api: api,
      share: share,
    );
    if (updated != null && mounted) {
      _showToast('已更新分享规则');
      _loadFeed();
    }
  }

  Widget _buildDisconnectedView(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(
                      Icons.groups_rounded,
                      size: 32,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '熟人小圈子与自定义分享',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '登录你的 NAS 服务端（与《迹忆》共用同一套账号）后，即可浏览圈内好友分享的音视频/图片/文档，支持在线流畅播放、一键转存到 NAS，或生成带提取码与有效期的 H5 外链。',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: widget.onOpenNasSpace,
                    icon: const Icon(Icons.login_rounded, size: 18),
                    label: const Text('去登录 NAS 空间'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _nas,
      builder: (context, _) {
        if (!_nas.isConnected) {
          return _buildDisconnectedView(context);
        }
        final theme = Theme.of(context);
        final isAdmin = _nas.currentUser?.admin ?? false;
        final isJiyi = _nas.isJiyiAccount;
        final baseUrl = _nas.api?.baseUrl ?? '';

        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(
                            value: false,
                            label: Text('圈子动态'),
                            icon: Icon(Icons.groups_outlined, size: 17),
                          ),
                          ButtonSegment(
                            value: true,
                            label: Text('我的分享'),
                            icon: Icon(Icons.folder_shared_outlined, size: 17),
                          ),
                        ],
                        selected: {_mineOnly},
                        showSelectedIcon: false,
                        onSelectionChanged: (v) {
                          setState(() => _mineOnly = v.first);
                          _loadFeed();
                        },
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (isAdmin && isJiyi)
                            OutlinedButton.icon(
                              onPressed:
                                  _creatingInvite ? null : _handleGenerateInvite,
                              icon: _creatingInvite
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(Icons.person_add_outlined, size: 17),
                              label: const Text('邀请好友'),
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          PopupMenuButton<bool>(
                            tooltip: '上传本地图片、视频或任意文件（默认不公开）',
                            onSelected: (mediaOnly) =>
                                _uploadLocalFilesPrivate(mediaOnly: mediaOnly),
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: true,
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.perm_media_outlined, size: 18),
                                  title: Text('上传图片 / 视频'),
                                  subtitle: Text(
                                    '默认存至私密空间 · 不公开',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                ),
                              ),
                              PopupMenuItem(
                                value: false,
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.upload_file_outlined, size: 18),
                                  title: Text('上传任意本地文件'),
                                  subtitle: Text(
                                    '默认存至私密空间 · 不公开',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                ),
                              ),
                            ],
                            child: IgnorePointer(
                              child: OutlinedButton.icon(
                                onPressed: () {},
                                icon: const Icon(Icons.cloud_upload_outlined, size: 17),
                                label: const Text('上传本地文件'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                              ),
                            ),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: () {
                              if (widget.onOpenNasFolder != null) {
                                widget.onOpenNasFolder!('private');
                              } else {
                                widget.onOpenNasSpace();
                              }
                            },
                            icon: const Icon(Icons.ios_share_rounded, size: 17),
                            label: const Text('去选文件分享'),
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                          IconButton(
                            tooltip: '刷新动态',
                            visualDensity: VisualDensity.compact,
                            onPressed: _loadFeed,
                            icon: const Icon(Icons.refresh_rounded),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          decoration: InputDecoration(
                            hintText: '搜索标题、附言、分享者或文件名…',
                            prefixIcon: const Icon(Icons.search_rounded, size: 20),
                            suffixIcon: _searchCtrl.text.isNotEmpty
                                ? IconButton(
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      setState(() {});
                                      _loadFeed();
                                    },
                                    icon: const Icon(Icons.clear_rounded, size: 18),
                                  )
                                : null,
                            isDense: true,
                            filled: true,
                            fillColor: Colors.white,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(
                                color: theme.colorScheme.outlineVariant,
                              ),
                            ),
                          ),
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (_) => _loadFeed(),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final (key, label) in _mediaFilters) ...[
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text(label),
                              selected: _mediaFilter == key,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) {
                                setState(() => _mediaFilter = key);
                                _loadFeed();
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: _loading && _shares.isEmpty
                        ? const Center(child: CircularProgressIndicator())
                        : _error != null
                            ? Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _error!,
                                      style: TextStyle(color: theme.colorScheme.error),
                                    ),
                                    const SizedBox(height: 8),
                                    OutlinedButton(
                                      onPressed: _loadFeed,
                                      child: const Text('重试'),
                                    ),
                                  ],
                                ),
                              )
                            : _shares.isEmpty
                                ? _EmptyCirclePlaceholder(
                                    mineOnly: _mineOnly,
                                    onOpenNasSpace: widget.onOpenNasSpace,
                                  )
                                : RefreshIndicator(
                                    onRefresh: _loadFeed,
                                    child: ListView.separated(
                                      itemCount: _shares.length,
                                      separatorBuilder: (_, _) =>
                                          const SizedBox(height: 10),
                                      itemBuilder: (context, index) {
                                        final share = _shares[index];
                                        return _ShareFeedCard(
                                          share: share,
                                          baseUrl: baseUrl,
                                          canManage: share.isOwner || isAdmin,
                                          onTap: () => _openDetail(share),
                                          onCopyLink: share.hasPublicLink
                                              ? () {
                                                  Clipboard.setData(
                                                    ClipboardData(
                                                      text: share.buildCopyMessage(
                                                        baseUrl,
                                                      ),
                                                    ),
                                                  );
                                                  _showToast('已复制分享文案与外链');
                                                }
                                              : null,
                                          onEdit: (share.isOwner || isAdmin)
                                              ? () => _quickEdit(share)
                                              : null,
                                        );
                                      },
                                    ),
                                  ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ShareFeedCard extends StatelessWidget {
  const _ShareFeedCard({
    required this.share,
    required this.baseUrl,
    required this.canManage,
    required this.onTap,
    this.onCopyLink,
    this.onEdit,
  });

  final CircleShare share;
  final String baseUrl;
  final bool canManage;
  final VoidCallback onTap;
  final VoidCallback? onCopyLink;
  final VoidCallback? onEdit;

  String _kindLabel(String k) {
    switch (k) {
      case 'video':
        return '视频';
      case 'audio':
        return '音频';
      case 'image':
        return '图片';
      case 'text':
        return '文本';
      default:
        return '文件';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final previewNames = share.items.take(3).map((e) => e.name).toList();

    return Card(
      elevation: 0,
      color: share.isActive ? Colors.white : Colors.grey.shade100,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: theme.colorScheme.primary.withValues(alpha: 0.13),
                    foregroundColor: theme.colorScheme.primary,
                    child: Text(
                      share.ownerName.isNotEmpty
                          ? share.ownerName.substring(0, 1).toUpperCase()
                          : '友',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          share.title,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            decoration: share.revoked
                                ? TextDecoration.lineThrough
                                : TextDecoration.none,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${share.ownerName} · ${formatTimestamp(share.createdDateTime)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (onCopyLink != null && share.isActive)
                    IconButton(
                      tooltip: '复制外链与提取码',
                      visualDensity: VisualDensity.compact,
                      onPressed: onCopyLink,
                      icon: const Icon(Icons.link_rounded, size: 20),
                    ),
                  if (onEdit != null)
                    IconButton(
                      tooltip: '编辑规则',
                      visualDensity: VisualDensity.compact,
                      onPressed: onEdit,
                      icon: const Icon(Icons.tune_rounded, size: 19),
                    ),
                ],
              ),
              if (share.note.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  share.note,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _Badge(
                    label: share.visibilityLabel,
                    color: theme.colorScheme.primary,
                  ),
                  _Badge(
                    label: share.allowDownload ? '可保存' : '仅预览',
                    color: share.allowDownload
                        ? Colors.teal.shade700
                        : Colors.amber.shade800,
                  ),
                  if (share.hasPasscode)
                    _Badge(
                      label: (share.passcode != null && share.passcode!.isNotEmpty)
                          ? '码 ${share.passcode}'
                          : '加密',
                      color: Colors.deepPurple.shade600,
                    ),
                  if (!share.isActive || share.expiresAt != null)
                    _Badge(
                      label: share.expirySummary,
                      color: share.isActive
                          ? Colors.blueGrey.shade700
                          : theme.colorScheme.error,
                    ),
                  for (final k in share.mediaKinds.take(3))
                    _Badge(
                      label: _kindLabel(k),
                      color: Colors.blueGrey.shade600,
                    ),
                ],
              ),
              if (previewNames.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  previewNames.join(' · ') +
                      (share.itemCount > 3 ? ' … 共 ${share.itemCount} 项' : ''),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${share.itemCount} 个文件 · ${formatBytes(share.totalBytes)}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                  Text(
                    '浏览 ${share.viewCount} · 转存 ${share.saveCount}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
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

class _EmptyCirclePlaceholder extends StatelessWidget {
  const _EmptyCirclePlaceholder({
    required this.mineOnly,
    required this.onOpenNasSpace,
  });

  final bool mineOnly;
  final VoidCallback onOpenNasSpace;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.groups_outlined,
            size: 54,
            color: theme.colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Text(
            mineOnly ? '你还没有发布过分享' : '小圈子里暂时还没有分享内容',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '在「NAS 空间」或「本地文件」选中任意文件/文件夹，点分享即可发到圈子或生成带口令的外链',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.tonalIcon(
            onPressed: onOpenNasSpace,
            icon: const Icon(Icons.dns_outlined, size: 18),
            label: const Text('去 NAS 空间挑选文件'),
          ),
        ],
      ),
    );
  }
}

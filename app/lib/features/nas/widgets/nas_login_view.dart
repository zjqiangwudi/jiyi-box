import 'package:flutter/material.dart';

import '../nas_controller.dart';

enum _NasAuthModeTab { jiyiLogin, jiyiRegister, token }

class NasLoginView extends StatefulWidget {
  const NasLoginView({
    super.key,
    required this.controller,
    required this.onShowToast,
  });

  final NasController controller;
  final void Function(String message, {bool isError}) onShowToast;

  @override
  State<NasLoginView> createState() => _NasLoginViewState();
}

class _NasLoginViewState extends State<NasLoginView> {
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _userCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();
  final TextEditingController _inviteCtrl = TextEditingController();
  final TextEditingController _tokenCtrl = TextEditingController();
  _NasAuthModeTab _authTab = _NasAuthModeTab.jiyiLogin;
  bool _obscurePass = true;
  bool _obscureToken = true;

  NasController get _ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    _syncInitialFields();
  }

  @override
  void didUpdateWidget(covariant NasLoginView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_urlCtrl.text.isEmpty && _ctrl.lastBaseUrl.isNotEmpty) {
      _urlCtrl.text = _ctrl.lastBaseUrl;
    }
  }

  void _syncInitialFields() {
    _urlCtrl.text = _ctrl.config?.normalizedBaseUrl ??
        (_ctrl.lastBaseUrl.isNotEmpty ? _ctrl.lastBaseUrl : '');
    _userCtrl.text = _ctrl.config?.accountName ?? '';
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _inviteCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleProbe() async {
    final info = await _ctrl.probeServer(_urlCtrl.text);
    if (!mounted || info == null) return;
    setState(() {
      _authTab = info.isJiyiMode ? _NasAuthModeTab.jiyiLogin : _NasAuthModeTab.token;
    });
    widget.onShowToast(
      info.isJiyiMode
          ? '已检测到迹忆生态 NAS（实例 ${info.jiyiInstanceId ?? '已绑定'}），请使用迹忆账号登录'
          : '已检测到独立模式 NAS 服务端（v${info.version}），请使用访问令牌连接',
    );
  }

  Future<void> _handleSubmitAuth() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) {
      widget.onShowToast(
        '请先填写 NAS 服务地址，例如 http://192.168.31.98:8790',
        isError: true,
      );
      return;
    }

    bool ok;
    switch (_authTab) {
      case _NasAuthModeTab.jiyiLogin:
        ok = await _ctrl.loginWithJiyi(
          baseUrl: url,
          name: _userCtrl.text,
          password: _passCtrl.text,
        );
      case _NasAuthModeTab.jiyiRegister:
        ok = await _ctrl.registerWithJiyi(
          baseUrl: url,
          name: _userCtrl.text,
          password: _passCtrl.text,
          invite: _inviteCtrl.text,
        );
      case _NasAuthModeTab.token:
        ok = await _ctrl.connectWithToken(
          baseUrl: url,
          token: _tokenCtrl.text,
        );
    }

    if (!mounted) return;
    if (ok) {
      _passCtrl.clear();
      _inviteCtrl.clear();
      widget.onShowToast('已登录 NAS 空间：${_ctrl.displayAccountName}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final busy = _ctrl.state == NasConnectionState.connecting;
    final probed = _ctrl.probedHealth;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(color: theme.colorScheme.outlineVariant),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primary.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              Icons.dns_rounded,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '连接 NAS 空间 · 迹忆统一账号',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '与《迹忆》共用同一账号，支持 NAS 离线下载、上传与在线播放',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _urlCtrl,
                              enabled: !busy,
                              decoration: const InputDecoration(
                                labelText: '磁匣 NAS 服务地址',
                                hintText: 'http://192.168.31.98:8790',
                                helperText: '填磁匣 NAS 端口（默认 8790），不是《迹忆》的 8788 端口',
                                prefixIcon: Icon(Icons.link_rounded),
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            height: 56,
                            child: OutlinedButton(
                              onPressed: (_ctrl.isProbing || busy) ? null : _handleProbe,
                              child: _ctrl.isProbing
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Text('检测服务'),
                            ),
                          ),
                        ],
                      ),
                      if (probed != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: (probed.isJiyiMode
                                    ? Colors.green.shade700
                                    : Colors.amber.shade800)
                                .withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                probed.isJiyiMode
                                    ? Icons.verified_user_outlined
                                    : Icons.key_outlined,
                                size: 18,
                                color: probed.isJiyiMode
                                    ? Colors.green.shade700
                                    : Colors.amber.shade800,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '${probed.isJiyiMode ? '已联通迹忆账号生态${probed.jiyiInstanceId != null ? ' · 实例 ${probed.jiyiInstanceId}' : ''}' : '独立访问令牌模式'}'
                                  ' · ${probed.isQbitBackend ? 'qBittorrent 强力内核${probed.qbitVersion != null ? ' ${probed.qbitVersion}' : ''}' : '内置 Rust 内核'}'
                                  '（v${probed.version}）',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: probed.isJiyiMode
                                        ? Colors.green.shade800
                                        : Colors.amber.shade900,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (_ctrl.probeError != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _ctrl.probeError!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      SegmentedButton<_NasAuthModeTab>(
                        segments: const [
                          ButtonSegment(
                            value: _NasAuthModeTab.jiyiLogin,
                            label: Text('迹忆登录'),
                            icon: Icon(Icons.person_outline, size: 17),
                          ),
                          ButtonSegment(
                            value: _NasAuthModeTab.jiyiRegister,
                            label: Text('邀请注册'),
                            icon: Icon(Icons.person_add_outlined, size: 17),
                          ),
                          ButtonSegment(
                            value: _NasAuthModeTab.token,
                            label: Text('独立令牌'),
                            icon: Icon(Icons.vpn_key_outlined, size: 17),
                          ),
                        ],
                        selected: {_authTab},
                        showSelectedIcon: false,
                        onSelectionChanged: busy
                            ? null
                            : (v) => setState(() => _authTab = v.first),
                      ),
                      const SizedBox(height: 16),
                      if (_authTab == _NasAuthModeTab.jiyiLogin ||
                          _authTab == _NasAuthModeTab.jiyiRegister) ...[
                        TextField(
                          controller: _userCtrl,
                          enabled: !busy,
                          decoration: const InputDecoration(
                            labelText: '迹忆用户名',
                            hintText: '输入你在《迹忆》中使用的账号名',
                            prefixIcon: Icon(Icons.account_circle_outlined),
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _passCtrl,
                          enabled: !busy,
                          obscureText: _obscurePass,
                          decoration: InputDecoration(
                            labelText: '迹忆密码',
                            prefixIcon: const Icon(Icons.lock_outline_rounded),
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              onPressed: () =>
                                  setState(() => _obscurePass = !_obscurePass),
                              icon: Icon(
                                _obscurePass
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                          onSubmitted: (_) {
                            if (_authTab == _NasAuthModeTab.jiyiLogin && !busy) {
                              _handleSubmitAuth();
                            }
                          },
                        ),
                        if (_authTab == _NasAuthModeTab.jiyiRegister) ...[
                          const SizedBox(height: 12),
                          TextField(
                            controller: _inviteCtrl,
                            enabled: !busy,
                            decoration: const InputDecoration(
                              labelText: '迹忆小圈子邀请码',
                              hintText: '向管理员获取邀请码，注册后同时可登录《迹忆》',
                              prefixIcon: Icon(Icons.confirmation_number_outlined),
                              border: OutlineInputBorder(),
                            ),
                            onSubmitted: (_) {
                              if (!busy) _handleSubmitAuth();
                            },
                          ),
                        ],
                      ] else ...[
                        TextField(
                          controller: _tokenCtrl,
                          enabled: !busy,
                          obscureText: _obscureToken,
                          decoration: InputDecoration(
                            labelText: 'NAS 访问令牌（Token）',
                            hintText: '服务端启动日志或 access_token.txt 中的密钥',
                            prefixIcon: const Icon(Icons.key_rounded),
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              onPressed: () =>
                                  setState(() => _obscureToken = !_obscureToken),
                              icon: Icon(
                                _obscureToken
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                          onSubmitted: (_) {
                            if (!busy) _handleSubmitAuth();
                          },
                        ),
                      ],
                      if (_ctrl.errorMessage != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.errorContainer,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _ctrl.errorMessage!,
                            style: TextStyle(
                              color: theme.colorScheme.onErrorContainer,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: busy ? null : _handleSubmitAuth,
                        icon: busy
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.login_rounded),
                        label: Text(
                          busy
                              ? '正在登录并校验身份…'
                              : switch (_authTab) {
                                  _NasAuthModeTab.jiyiLogin => '使用迹忆账号登录',
                                  _NasAuthModeTab.jiyiRegister => '注册迹忆账号并登录',
                                  _NasAuthModeTab.token => '使用独立令牌连接',
                                },
                        ),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Card(
                elevation: 0,
                color: theme.colorScheme.surfaceContainerLowest,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: theme.colorScheme.outlineVariant),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '服务端联动说明（飞牛OS / Docker / 本机）',
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '启动磁匣 NAS 服务端时配置 JIYI_AUTH_URL 指向你的《迹忆》服务（如 http://192.168.31.98:8788），'
                        '即可直接用《迹忆》的用户名密码登录，默认监听 8790 端口。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

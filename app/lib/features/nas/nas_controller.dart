import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/engine/magnet_api.dart';
import '../../core/engine/nas_api.dart';
import '../../core/models/nas_models.dart';

enum NasConnectionState { unconfigured, connecting, connected, failed }

class NasController extends ChangeNotifier {
  NasConnectionState state = NasConnectionState.unconfigured;
  NasServerConfig? config;
  NasApiClient? api;
  NasHealthInfo? healthInfo;
  NasUserProfile? currentUser;

  bool isProbing = false;
  NasHealthInfo? probedHealth;
  String? probeError;

  String? errorMessage;
  String lastBaseUrl = '';

  String _configPath = '';

  bool get isConnected => state == NasConnectionState.connected && api != null;

  String get serverVersion => healthInfo?.version ?? '0.1.0';

  String get displayAccountName =>
      currentUser?.name ?? config?.accountName ?? 'NAS 用户';

  bool get isJiyiAccount =>
      currentUser?.isJiyiEcosystem ?? (healthInfo?.isJiyiMode ?? false);

  MagnetApiClient? createMagnetApiClient() {
    final cfg = config;
    if (!isConnected || cfg == null) return null;
    return MagnetApiClient(
      baseUrl: cfg.normalizedBaseUrl,
      authToken: cfg.token,
    );
  }

  Future<void> initialize() async {
    final support = await getApplicationSupportDirectory();
    _configPath = p.join(support.path, 'nas_config.json');

    final loaded = await _readConfig();
    if (loaded == null || !loaded.isConfigured) {
      state = NasConnectionState.unconfigured;
      notifyListeners();
      return;
    }

    lastBaseUrl = loaded.normalizedBaseUrl;
    config = loaded;
    await connectWithConfig(loaded, persist: false);
  }

  Future<NasHealthInfo?> probeServer(String baseUrl) async {
    final normalized = normalizeNasBaseUrl(baseUrl);
    lastBaseUrl = normalized;
    isProbing = true;
    probeError = null;
    notifyListeners();

    try {
      final info = await NasApiClient.probeHealth(normalized);
      probedHealth = info;
      probeError = null;
      isProbing = false;
      notifyListeners();
      return info;
    } catch (e) {
      probedHealth = null;
      probeError = e.toString();
      isProbing = false;
      notifyListeners();
      return null;
    }
  }

  Future<bool> loginWithJiyi({
    required String baseUrl,
    required String name,
    required String password,
  }) async {
    final normalized = normalizeNasBaseUrl(baseUrl);
    lastBaseUrl = normalized;
    state = NasConnectionState.connecting;
    errorMessage = null;
    notifyListeners();

    try {
      final result = await NasApiClient.loginWithJiyi(
        baseUrl: normalized,
        name: name,
        password: password,
      );
      return await connectWithConfig(
        NasServerConfig(
          baseUrl: normalized,
          token: result.token,
          authMode: 'jiyi',
          accountName: result.user.name,
          accountId: result.user.accountId,
          isAdmin: result.user.admin,
          instanceId: result.user.instanceId,
        ),
        persist: true,
      );
    } catch (e) {
      api = null;
      currentUser = null;
      state = NasConnectionState.failed;
      errorMessage = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<bool> registerWithJiyi({
    required String baseUrl,
    required String name,
    required String password,
    required String invite,
  }) async {
    final normalized = normalizeNasBaseUrl(baseUrl);
    lastBaseUrl = normalized;
    state = NasConnectionState.connecting;
    errorMessage = null;
    notifyListeners();

    try {
      final result = await NasApiClient.registerWithJiyi(
        baseUrl: normalized,
        name: name,
        password: password,
        invite: invite,
      );
      return await connectWithConfig(
        NasServerConfig(
          baseUrl: normalized,
          token: result.token,
          authMode: 'jiyi',
          accountName: result.user.name,
          accountId: result.user.accountId,
          isAdmin: result.user.admin,
          instanceId: result.user.instanceId,
        ),
        persist: true,
      );
    } catch (e) {
      api = null;
      currentUser = null;
      state = NasConnectionState.failed;
      errorMessage = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<bool> connectWithToken({
    required String baseUrl,
    required String token,
  }) async {
    final normalized = normalizeNasBaseUrl(baseUrl);
    lastBaseUrl = normalized;
    return connectWithConfig(
      NasServerConfig(
        baseUrl: normalized,
        token: token.trim(),
        authMode: 'token',
      ),
      persist: true,
    );
  }

  Future<bool> connectWithConfig(
    NasServerConfig nextConfig, {
    bool persist = true,
  }) async {
    final normalized = nextConfig.copyWith(
      baseUrl: nextConfig.normalizedBaseUrl,
      token: nextConfig.token.trim(),
    );
    if (!normalized.isConfigured) {
      state = NasConnectionState.failed;
      errorMessage = '请填写完整的 NAS 地址和登录凭证';
      notifyListeners();
      return false;
    }

    lastBaseUrl = normalized.baseUrl;
    state = NasConnectionState.connecting;
    errorMessage = null;
    notifyListeners();

    try {
      final client = NasApiClient(
        baseUrl: normalized.baseUrl,
        token: normalized.token,
      );
      final health = await client.health();
      if (!health.ok) {
        throw const EngineApiException('服务端未返回有效健康状态');
      }
      final profile = await client.fetchMe();

      final enriched = normalized.copyWith(
        authMode: profile.isJiyiEcosystem ? 'jiyi' : 'token',
        accountName: profile.name,
        accountId: profile.accountId,
        isAdmin: profile.admin,
        instanceId: profile.instanceId,
      );

      config = enriched;
      api = client;
      healthInfo = health;
      probedHealth = health;
      currentUser = profile;
      state = NasConnectionState.connected;
      errorMessage = null;
      if (persist) {
        await _saveConfig(enriched);
      }
      notifyListeners();
      return true;
    } catch (e) {
      config = normalized;
      api = null;
      currentUser = null;
      state = NasConnectionState.failed;
      errorMessage = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<void> disconnectAndClear() async {
    if (config != null && config!.normalizedBaseUrl.isNotEmpty) {
      lastBaseUrl = config!.normalizedBaseUrl;
    }
    config = null;
    api = null;
    healthInfo = null;
    currentUser = null;
    errorMessage = null;
    state = NasConnectionState.unconfigured;
    if (_configPath.isNotEmpty) {
      final f = File(_configPath);
      if (await f.exists()) {
        await f.delete();
      }
    }
    notifyListeners();
  }

  Future<NasServerConfig?> _readConfig() async {
    try {
      final f = File(_configPath);
      if (!await f.exists()) return null;
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is Map<String, dynamic>) {
        return NasServerConfig.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }

  Future<void> _saveConfig(NasServerConfig cfg) async {
    if (_configPath.isEmpty) return;
    final f = File(_configPath);
    await f.parent.create(recursive: true);
    await f.writeAsString(jsonEncode(cfg.toJson()));
  }
}

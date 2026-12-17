class NasHealthInfo {
  final bool ok;
  final String mode;
  final String version;
  final String authMode;
  final String? jiyiAuthUrl;
  final String? jiyiInstanceId;
  final String downloadBackend;
  final String? qbitVersion;

  const NasHealthInfo({
    required this.ok,
    required this.mode,
    required this.version,
    required this.authMode,
    this.jiyiAuthUrl,
    this.jiyiInstanceId,
    this.downloadBackend = 'builtin',
    this.qbitVersion,
  });

  bool get isJiyiMode => authMode == 'jiyi';
  bool get isQbitBackend => downloadBackend == 'qbittorrent';

  factory NasHealthInfo.fromJson(Map<String, dynamic> json) {
    return NasHealthInfo(
      ok: (json['ok'] as bool?) ?? false,
      mode: (json['mode'] ?? 'nas') as String,
      version: (json['version'] ?? '0.1.0') as String,
      authMode: (json['auth_mode'] ?? 'token') as String,
      jiyiAuthUrl: json['jiyi_auth_url'] as String?,
      jiyiInstanceId: json['jiyi_instance_id'] as String?,
      downloadBackend: (json['download_backend'] ?? 'builtin') as String,
      qbitVersion: json['qbit_version'] as String?,
    );
  }
}

class NasUserProfile {
  final String accountId;
  final String name;
  final bool admin;
  final String instanceId;

  const NasUserProfile({
    required this.accountId,
    required this.name,
    required this.admin,
    required this.instanceId,
  });

  bool get isJiyiEcosystem =>
      instanceId.isNotEmpty && instanceId != 'standalone';

  Map<String, dynamic> toJson() => {
        'accountId': accountId,
        'name': name,
        'admin': admin,
        'instanceId': instanceId,
      };

  factory NasUserProfile.fromJson(Map<String, dynamic> json) {
    return NasUserProfile(
      accountId: (json['accountId'] ?? json['account_id'] ?? '') as String,
      name: (json['name'] ?? 'NAS 用户') as String,
      admin: (json['admin'] as bool?) ?? false,
      instanceId: (json['instanceId'] ?? json['instance_id'] ?? '') as String,
    );
  }
}

class NasLoginResult {
  final String token;
  final NasUserProfile user;

  const NasLoginResult({
    required this.token,
    required this.user,
  });

  factory NasLoginResult.fromJson(Map<String, dynamic> json) {
    return NasLoginResult(
      token: (json['token'] ?? '') as String,
      user: NasUserProfile.fromJson(json),
    );
  }
}

class NasServerConfig {
  final String baseUrl;
  final String token;
  final String authMode;
  final String? accountName;
  final String? accountId;
  final bool isAdmin;
  final String? instanceId;

  const NasServerConfig({
    required this.baseUrl,
    required this.token,
    this.authMode = 'jiyi',
    this.accountName,
    this.accountId,
    this.isAdmin = false,
    this.instanceId,
  });

  bool get isConfigured => baseUrl.trim().isNotEmpty && token.trim().isNotEmpty;

  String get normalizedBaseUrl => normalizeNasBaseUrl(baseUrl);

  NasServerConfig copyWith({
    String? baseUrl,
    String? token,
    String? authMode,
    String? accountName,
    String? accountId,
    bool? isAdmin,
    String? instanceId,
  }) {
    return NasServerConfig(
      baseUrl: baseUrl ?? this.baseUrl,
      token: token ?? this.token,
      authMode: authMode ?? this.authMode,
      accountName: accountName ?? this.accountName,
      accountId: accountId ?? this.accountId,
      isAdmin: isAdmin ?? this.isAdmin,
      instanceId: instanceId ?? this.instanceId,
    );
  }

  Map<String, dynamic> toJson() => {
        'base_url': normalizedBaseUrl,
        'token': token.trim(),
        'auth_mode': authMode,
        if (accountName != null) 'account_name': accountName,
        if (accountId != null) 'account_id': accountId,
        'is_admin': isAdmin,
        if (instanceId != null) 'instance_id': instanceId,
      };

  factory NasServerConfig.fromJson(Map<String, dynamic> json) {
    return NasServerConfig(
      baseUrl: (json['base_url'] ?? '') as String,
      token: (json['token'] ?? '') as String,
      authMode: (json['auth_mode'] ?? 'token') as String,
      accountName: json['account_name'] as String?,
      accountId: json['account_id'] as String?,
      isAdmin: (json['is_admin'] as bool?) ?? false,
      instanceId: json['instance_id'] as String?,
    );
  }
}

String normalizeNasBaseUrl(String raw) {
  var s = raw.trim();
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  if (s.isNotEmpty && !s.startsWith('http://') && !s.startsWith('https://')) {
    s = 'http://$s';
  }
  return s;
}

class NasEntry {
  final String name;
  final String relPath;
  final bool isDir;
  final int sizeBytes;
  final int childCount;
  final int modifiedTs;
  final String mimeType;
  final bool protected;
  final bool isPrivate;

  const NasEntry({
    required this.name,
    required this.relPath,
    required this.isDir,
    required this.sizeBytes,
    required this.childCount,
    required this.modifiedTs,
    required this.mimeType,
    required this.protected,
    this.isPrivate = false,
  });

  DateTime get modified =>
      DateTime.fromMillisecondsSinceEpoch(modifiedTs * 1000, isUtc: false);

  factory NasEntry.fromJson(Map<String, dynamic> json) {
    final relPath = (json['rel_path'] ?? '') as String;
    return NasEntry(
      name: (json['name'] ?? '') as String,
      relPath: relPath,
      isDir: (json['is_dir'] as bool?) ?? false,
      sizeBytes: (json['size_bytes'] as num? ?? 0).toInt(),
      childCount: (json['child_count'] as num? ?? 0).toInt(),
      modifiedTs: (json['modified_ts'] as num? ?? 0).toInt(),
      mimeType: (json['mime_type'] ?? 'application/octet-stream') as String,
      protected: (json['protected'] as bool?) ?? false,
      isPrivate: (json['is_private'] as bool?) ??
          (relPath == 'private' || relPath.startsWith('private/')),
    );
  }
}

class NasListResult {
  final String currentPath;
  final List<NasEntry> entries;

  const NasListResult({
    required this.currentPath,
    required this.entries,
  });

  factory NasListResult.fromJson(Map<String, dynamic> json) {
    final raw = (json['entries'] as List<dynamic>? ?? const []);
    return NasListResult(
      currentPath: (json['current_path'] ?? '') as String,
      entries: raw
          .map((e) => NasEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class NasTextChunk {
  final String relPath;
  final String name;
  final String content;
  final int offset;
  final int loadedBytes;
  final int totalBytes;
  final bool hasMore;

  const NasTextChunk({
    required this.relPath,
    required this.name,
    required this.content,
    required this.offset,
    required this.loadedBytes,
    required this.totalBytes,
    required this.hasMore,
  });

  factory NasTextChunk.fromJson(Map<String, dynamic> json) {
    return NasTextChunk(
      relPath: (json['rel_path'] ?? '') as String,
      name: (json['name'] ?? '') as String,
      content: (json['content'] ?? '') as String,
      offset: (json['offset'] as num? ?? 0).toInt(),
      loadedBytes: (json['loaded_bytes'] as num? ?? 0).toInt(),
      totalBytes: (json['total_bytes'] as num? ?? 0).toInt(),
      hasMore: (json['has_more'] as bool?) ?? false,
    );
  }
}

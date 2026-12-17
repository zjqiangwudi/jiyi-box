class ShareItem {
  final int id;
  final String name;
  final int sizeBytes;
  final String mimeType;
  final String mediaKind;

  const ShareItem({
    required this.id,
    required this.name,
    required this.sizeBytes,
    required this.mimeType,
    required this.mediaKind,
  });

  bool get isVideo => mediaKind == 'video';
  bool get isAudio => mediaKind == 'audio';
  bool get isMedia => isVideo || isAudio;
  bool get isImage => mediaKind == 'image';
  bool get isText => mediaKind == 'text';
  bool get isPreviewable => isMedia || isImage || isText;

  factory ShareItem.fromJson(Map<String, dynamic> json) {
    return ShareItem(
      id: (json['id'] as num? ?? 0).toInt(),
      name: (json['name'] ?? '') as String,
      sizeBytes: (json['size_bytes'] as num? ?? 0).toInt(),
      mimeType: (json['mime_type'] ?? 'application/octet-stream') as String,
      mediaKind: (json['media_kind'] ?? 'file') as String,
    );
  }
}

class CircleShare {
  final String id;
  final String ownerId;
  final String ownerName;
  final bool isOwner;
  final String title;
  final String note;
  final String visibility; // 'circle' | 'link' | 'both'
  final bool allowDownload;
  final bool hasPasscode;
  final String? passcode;
  final String sourceMagnet;
  final int? expiresAt;
  final bool isExpired;
  final bool revoked;
  final int viewCount;
  final int saveCount;
  final int createdAt;
  final String sharePath;
  final int itemCount;
  final int totalBytes;
  final List<String> mediaKinds;
  final List<ShareItem> items;

  const CircleShare({
    required this.id,
    required this.ownerId,
    required this.ownerName,
    required this.isOwner,
    required this.title,
    required this.note,
    required this.visibility,
    required this.allowDownload,
    required this.hasPasscode,
    this.passcode,
    required this.sourceMagnet,
    this.expiresAt,
    required this.isExpired,
    required this.revoked,
    required this.viewCount,
    required this.saveCount,
    required this.createdAt,
    required this.sharePath,
    required this.itemCount,
    required this.totalBytes,
    required this.mediaKinds,
    required this.items,
  });

  bool get hasPublicLink => visibility == 'link' || visibility == 'both';
  bool get isInCircle => visibility == 'circle' || visibility == 'both';
  bool get isActive => !revoked && !isExpired;

  DateTime get createdDateTime =>
      DateTime.fromMillisecondsSinceEpoch(createdAt * 1000, isUtc: false);

  DateTime? get expiresDateTime => expiresAt == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(expiresAt! * 1000, isUtc: false);

  String get visibilityLabel {
    switch (visibility) {
      case 'circle':
        return '仅小圈子';
      case 'link':
        return '仅外链';
      default:
        return '圈子 + 外链';
    }
  }

  String get expirySummary {
    if (revoked) return '已撤回';
    if (isExpired) return '已过期';
    final exp = expiresDateTime;
    if (exp == null) return '永久有效';
    final diff = exp.difference(DateTime.now());
    if (diff.inDays >= 1) return '${diff.inDays} 天后过期';
    if (diff.inHours >= 1) return '${diff.inHours} 小时后过期';
    if (diff.inMinutes >= 1) return '${diff.inMinutes} 分钟后过期';
    return '即将过期';
  }

  String buildFullWebUrl(String normalizedBaseUrl) {
    final cleanBase = normalizedBaseUrl.replaceAll(RegExp(r'/+$'), '');
    return '$cleanBase$sharePath';
  }

  String buildCopyMessage(String normalizedBaseUrl) {
    final url = buildFullWebUrl(normalizedBaseUrl);
    final buf = StringBuffer();
    buf.writeln('【迹忆磁匣分享】$title');
    if (note.isNotEmpty) {
      buf.writeln(note);
    }
    buf.writeln('打开查看：$url');
    if (hasPasscode && passcode != null && passcode!.isNotEmpty) {
      buf.writeln('提取码：$passcode');
    }
    if (!allowDownload) {
      buf.writeln('（当前设置为仅在线预览）');
    }
    return buf.toString().trim();
  }

  factory CircleShare.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>? ?? const []);
    final rawKinds = (json['media_kinds'] as List<dynamic>? ?? const []);
    return CircleShare(
      id: (json['id'] ?? '') as String,
      ownerId: (json['owner_id'] ?? '') as String,
      ownerName: (json['owner_name'] ?? '成员') as String,
      isOwner: (json['is_owner'] as bool?) ?? false,
      title: (json['title'] ?? '') as String,
      note: (json['note'] ?? '') as String,
      visibility: (json['visibility'] ?? 'both') as String,
      allowDownload: (json['allow_download'] as bool?) ?? true,
      hasPasscode: (json['has_passcode'] as bool?) ?? false,
      passcode: json['passcode'] as String?,
      sourceMagnet: (json['source_magnet'] ?? '') as String,
      expiresAt: (json['expires_at'] as num?)?.toInt(),
      isExpired: (json['is_expired'] as bool?) ?? false,
      revoked: (json['revoked'] as bool?) ?? false,
      viewCount: (json['view_count'] as num? ?? 0).toInt(),
      saveCount: (json['save_count'] as num? ?? 0).toInt(),
      createdAt: (json['created_at'] as num? ?? 0).toInt(),
      sharePath: (json['share_path'] ?? '/s/${json['id'] ?? ''}') as String,
      itemCount: (json['item_count'] as num? ?? rawItems.length).toInt(),
      totalBytes: (json['total_bytes'] as num? ?? 0).toInt(),
      mediaKinds: rawKinds.map((e) => e.toString()).toList(),
      items: rawItems
          .map((e) => ShareItem.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class ShareSaveResult {
  final String savedDir;
  final int savedCount;
  final int totalBytes;

  const ShareSaveResult({
    required this.savedDir,
    required this.savedCount,
    required this.totalBytes,
  });

  factory ShareSaveResult.fromJson(Map<String, dynamic> json) {
    return ShareSaveResult(
      savedDir: (json['saved_dir'] ?? '') as String,
      savedCount: (json['saved_count'] as num? ?? 0).toInt(),
      totalBytes: (json['total_bytes'] as num? ?? 0).toInt(),
    );
  }
}

class JiyiInviteCode {
  final String code;
  final int days;
  final int uses;
  final String serviceUrl;

  const JiyiInviteCode({
    required this.code,
    required this.days,
    required this.uses,
    required this.serviceUrl,
  });

  factory JiyiInviteCode.fromJson(Map<String, dynamic> json) {
    return JiyiInviteCode(
      code: (json['code'] ?? '') as String,
      days: (json['days'] as num? ?? 7).toInt(),
      uses: (json['uses'] as num? ?? 1).toInt(),
      serviceUrl: (json['serviceUrl'] ?? json['service_url'] ?? '') as String,
    );
  }
}

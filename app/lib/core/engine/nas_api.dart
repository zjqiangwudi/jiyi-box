import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../models/nas_models.dart';
import '../models/share_models.dart';
import 'magnet_api.dart';

class NasApiClient {
  NasApiClient({
    required String baseUrl,
    required this.token,
  })  : baseUrl = normalizeNasBaseUrl(baseUrl),
        _dio = Dio(
          BaseOptions(
            baseUrl: normalizeNasBaseUrl(baseUrl),
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 60),
            sendTimeout: const Duration(minutes: 5),
            headers: {
              'Authorization': 'Bearer ${token.trim()}',
            },
          ),
        );

  final String baseUrl;
  final String token;
  final Dio _dio;

  static Dio _publicDio(String baseUrl) => Dio(
        BaseOptions(
          baseUrl: normalizeNasBaseUrl(baseUrl),
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 20),
          headers: const {'Content-Type': 'application/json'},
        ),
      );

  /// Probes `/api/v1/health` without authentication to discover Jiyi SSO & download backend mode.
  /// If the user accidentally entered their Jiyi main server port (e.g. `:8788`), detects `/api/v2/status`
  /// and returns a clear Chinese hint pointing them to port `:8790`.
  static Future<NasHealthInfo> probeHealth(String baseUrl) async {
    final cleaned = normalizeNasBaseUrl(baseUrl);
    if (cleaned.isEmpty) {
      throw const EngineApiException('请输入 NAS 服务地址');
    }
    final dio = _publicDio(cleaned);
    try {
      final resp = await dio.get<Map<String, dynamic>>('/api/v1/health');
      final info = NasHealthInfo.fromJson(resp.data ?? const {});
      if (!info.ok) {
        throw const EngineApiException('目标地址不是有效的迹忆磁匣 NAS 服务端');
      }
      return info;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        final jiyiHint = await _detectJiyiMainServerHint(dio, cleaned);
        if (jiyiHint != null) {
          throw EngineApiException(jiyiHint, statusCode: 404);
        }
      }
      throw _wrapError(e, '无法连接到 NAS 服务端');
    }
  }

  static Future<String?> _detectJiyiMainServerHint(Dio dio, String cleanedUrl) async {
    try {
      final statusResp = await dio.get<Map<String, dynamic>>('/api/v2/status');
      final data = statusResp.data;
      if (data != null && (data['instanceId'] != null || data['appVersion'] != null)) {
        final uri = Uri.tryParse(cleanedUrl);
        final host = uri?.host ?? '192.168.31.98';
        final scheme = (uri?.scheme.isNotEmpty ?? false) ? uri!.scheme : 'http';
        final inst = data['instanceId']?.toString() ?? '';
        final instSuffix = inst.isNotEmpty ? '（实例 $inst）' : '';
        return '检测到该地址是《迹忆》主服务$instSuffix，不是「迹忆磁匣」NAS 服务端。'
            '请先在飞牛OS 启动磁匣 NAS 容器，再填写磁匣端口（默认 $scheme://$host:8790）。';
      }
    } catch (_) {}
    return null;
  }

  /// Authenticates via the NAS server's delegated Jiyi account endpoint (`/api/v1/auth/login`).
  static Future<NasLoginResult> loginWithJiyi({
    required String baseUrl,
    required String name,
    required String password,
  }) async {
    final cleaned = normalizeNasBaseUrl(baseUrl);
    if (cleaned.isEmpty) {
      throw const EngineApiException('请输入 NAS 服务地址');
    }
    if (name.trim().isEmpty || password.isEmpty) {
      throw const EngineApiException('请输入迹忆账号和密码');
    }
    try {
      final resp = await _publicDio(cleaned).post<Map<String, dynamic>>(
        '/api/v1/auth/login',
        data: {
          'name': name.trim(),
          'password': password,
        },
      );
      final parsed = NasLoginResult.fromJson(resp.data ?? const {});
      if (parsed.token.isEmpty) {
        throw const EngineApiException('登录响应缺少会话令牌');
      }
      return parsed;
    } on DioException catch (e) {
      throw _wrapError(e, '迹忆账号登录失败');
    }
  }

  /// Registers a new member account in Jiyi using a circle invite code (`/api/v1/auth/register`).
  static Future<NasLoginResult> registerWithJiyi({
    required String baseUrl,
    required String name,
    required String password,
    required String invite,
  }) async {
    final cleaned = normalizeNasBaseUrl(baseUrl);
    if (cleaned.isEmpty) {
      throw const EngineApiException('请输入 NAS 服务地址');
    }
    if (name.trim().isEmpty || password.isEmpty || invite.trim().isEmpty) {
      throw const EngineApiException('请完整填写用户名、密码与迹忆邀请码');
    }
    try {
      final resp = await _publicDio(cleaned).post<Map<String, dynamic>>(
        '/api/v1/auth/register',
        data: {
          'name': name.trim(),
          'password': password,
          'invite': invite.trim(),
        },
      );
      final parsed = NasLoginResult.fromJson(resp.data ?? const {});
      if (parsed.token.isEmpty) {
        throw const EngineApiException('注册响应缺少会话令牌');
      }
      return parsed;
    } on DioException catch (e) {
      throw _wrapError(e, '迹忆账号注册失败');
    }
  }

  Future<NasHealthInfo> health() async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>('/api/v1/health');
      return NasHealthInfo.fromJson(resp.data ?? const {});
    } on DioException catch (e) {
      throw _wrapError(e, '无法连接到 NAS 服务');
    }
  }

  Future<NasUserProfile> fetchMe() async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>('/api/v1/auth/me');
      return NasUserProfile.fromJson(resp.data ?? const {});
    } on DioException catch (e) {
      throw _wrapError(e, '校验登录身份失败');
    }
  }

  Future<NasListResult> listFiles([String relPath = '']) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        '/api/v1/nas/files',
        queryParameters: {'path': relPath},
      );
      return NasListResult.fromJson(resp.data ?? const {});
    } on DioException catch (e) {
      throw _wrapError(e, '读取 NAS 目录失败');
    }
  }

  Future<void> createFolder(String relPath) async {
    try {
      await _dio.post<void>(
        '/api/v1/nas/mkdir',
        data: {'path': relPath},
      );
    } on DioException catch (e) {
      throw _wrapError(e, '新建 NAS 文件夹失败');
    }
  }

  Future<(int, int)> deletePaths(List<String> paths) async {
    try {
      final resp = await _dio.delete<Map<String, dynamic>>(
        '/api/v1/nas/files',
        data: {'paths': paths},
      );
      final data = resp.data ?? const {};
      return (
        (data['deleted'] as num? ?? 0).toInt(),
        (data['failed'] as num? ?? 0).toInt(),
      );
    } on DioException catch (e) {
      throw _wrapError(e, '删除 NAS 文件失败');
    }
  }

  Future<NasTextChunk> readTextChunk(
    String relPath, {
    int offset = 0,
    int limit = 512 * 1024,
  }) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        '/api/v1/nas/text',
        queryParameters: {
          'path': relPath,
          'offset': offset,
          'limit': limit,
        },
      );
      return NasTextChunk.fromJson(resp.data ?? const {});
    } on DioException catch (e) {
      throw _wrapError(e, '读取 NAS 文本文件失败');
    }
  }

  String buildStreamUrl(String relPath, {bool download = false}) {
    final params = <String, String>{
      'path': relPath,
      'token': token.trim(),
      if (download) 'download': 'true',
    };
    return Uri.parse('$baseUrl/api/v1/nas/stream')
        .replace(queryParameters: params)
        .toString();
  }

  /// Streams a local file to NAS in 4 MiB chunks with progress reporting.
  /// Defaults to the user's personal `private` vault (not public to other members).
  Future<String> uploadFileChunked(
    File localFile, {
    String targetDir = 'private',
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (!await localFile.exists()) {
      throw const EngineApiException('本地文件不存在，无法上传');
    }
    final filename = p.basename(localFile.path);
    final totalSize = await localFile.length();
    const chunkSize = 4 * 1024 * 1024;

    String? uploadId;
    try {
      final initResp = await _dio.post<Map<String, dynamic>>(
        '/api/v1/uploads/init',
        data: {
          'filename': filename,
          'target_dir': targetDir,
          'total_size': totalSize,
          'chunk_size': chunkSize,
        },
        cancelToken: cancelToken,
      );
      final initData = initResp.data ?? const {};
      uploadId = initData['upload_id'] as String?;
      final serverChunkSize = (initData['chunk_size'] as num? ?? chunkSize).toInt();
      final totalChunks = (initData['total_chunks'] as num? ?? 0).toInt();
      if (uploadId == null || uploadId.isEmpty) {
        throw const EngineApiException('初始化上传会话失败');
      }

      onProgress?.call(0, totalSize);

      if (totalChunks > 0) {
        final raf = await localFile.open();
        try {
          var uploadedSoFar = 0;
          for (var idx = 0; idx < totalChunks; idx++) {
            final start = idx * serverChunkSize;
            final len = (totalSize - start).clamp(0, serverChunkSize);
            await raf.setPosition(start);
            final bytes = await raf.read(len);

            await _dio.put<void>(
              '/api/v1/uploads/$uploadId/chunks/$idx',
              data: Stream.fromIterable([bytes]),
              options: Options(
                contentType: 'application/octet-stream',
                headers: {
                  Headers.contentLengthHeader: bytes.length,
                },
              ),
              cancelToken: cancelToken,
              onSendProgress: (sent, _) {
                onProgress?.call((uploadedSoFar + sent).clamp(0, totalSize), totalSize);
              },
            );
            uploadedSoFar += bytes.length;
            onProgress?.call(uploadedSoFar, totalSize);
          }
        } finally {
          await raf.close();
        }
      }

      final doneResp = await _dio.post<Map<String, dynamic>>(
        '/api/v1/uploads/$uploadId/complete',
        cancelToken: cancelToken,
      );
      final asset = doneResp.data?['asset'] as Map<String, dynamic>?;
      return (asset?['rel_path'] as String?) ?? '$targetDir/$filename';
    } on DioException catch (e) {
      if (uploadId != null) {
        try {
          await _dio.delete<void>('/api/v1/uploads/$uploadId');
        } catch (_) {}
      }
      if (CancelToken.isCancel(e)) {
        throw const EngineApiException('上传已取消');
      }
      throw _wrapError(e, '上传到 NAS 失败');
    } catch (e) {
      if (uploadId != null) {
        try {
          await _dio.delete<void>('/api/v1/uploads/$uploadId');
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Downloads a NAS file directly into `saveFilePath` with progress callback.
  Future<void> downloadFileToLocal(
    String relPath,
    String saveFilePath, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    try {
      final file = File(saveFilePath);
      await file.parent.create(recursive: true);
      await _dio.download(
        '/api/v1/nas/stream',
        saveFilePath,
        queryParameters: {'path': relPath, 'download': 'true'},
        cancelToken: cancelToken,
        onReceiveProgress: onProgress,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        throw const EngineApiException('下载已取消');
      }
      throw _wrapError(e, '从 NAS 保存到本地失败');
    }
  }

  // -------------------------------------------------------------------------
  // Circle feed, custom shares, and Jiyi invite code APIs
  // -------------------------------------------------------------------------

  Future<JiyiInviteCode> createJiyiInvite() async {
    try {
      final resp = await _dio.post<Map<String, dynamic>>('/api/v1/auth/invites');
      return JiyiInviteCode.fromJson(resp.data ?? const {});
    } on DioException catch (e) {
      throw _wrapError(e, '生成小圈子邀请码失败');
    }
  }

  Future<List<CircleShare>> listCircleFeed({
    String? query,
    String? mediaType,
    bool mine = false,
    int limit = 50,
    int offset = 0,
  }) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        '/api/v1/circle/feed',
        queryParameters: {
          if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
          if (mediaType != null && mediaType != 'all') 'type': mediaType,
          if (mine) 'mine': 'true',
          'limit': limit,
          'offset': offset,
        },
      );
      final raw = (resp.data?['shares'] as List<dynamic>? ?? const []);
      return raw
          .map((e) => CircleShare.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      throw _wrapError(e, '加载小圈子动态失败');
    }
  }

  Future<CircleShare> createShare({
    required List<String> paths,
    String title = '',
    String note = '',
    String visibility = 'both',
    bool allowDownload = true,
    String passcode = '',
    String sourceMagnet = '',
    int? expiresInHours,
  }) async {
    try {
      final resp = await _dio.post<Map<String, dynamic>>(
        '/api/v1/shares',
        data: {
          'title': title.trim(),
          'note': note.trim(),
          'paths': paths,
          'visibility': visibility,
          'allow_download': allowDownload,
          'passcode': passcode.trim(),
          'source_magnet': sourceMagnet.trim(),
          'expires_in_hours': ?expiresInHours,
        },
      );
      return CircleShare.fromJson(resp.data ?? const {});
    } on DioException catch (e) {
      throw _wrapError(e, '创建分享失败');
    }
  }

  Future<CircleShare> getShareDetail(String shareId) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>('/api/v1/shares/$shareId');
      return CircleShare.fromJson(resp.data ?? const {});
    } on DioException catch (e) {
      throw _wrapError(e, '加载分享详情失败');
    }
  }

  Future<CircleShare> updateShare(
    String shareId, {
    String? title,
    String? note,
    String? visibility,
    bool? allowDownload,
    String? passcode,
    String? sourceMagnet,
    int? expiresInHours,
    bool? revoked,
  }) async {
    try {
      final resp = await _dio.patch<Map<String, dynamic>>(
        '/api/v1/shares/$shareId',
        data: {
          if (title != null) 'title': title.trim(),
          if (note != null) 'note': note.trim(),
          'visibility': ?visibility,
          'allow_download': ?allowDownload,
          if (passcode != null) 'passcode': passcode.trim(),
          if (sourceMagnet != null) 'source_magnet': sourceMagnet.trim(),
          'expires_in_hours': ?expiresInHours,
          'revoked': ?revoked,
        },
      );
      return CircleShare.fromJson(resp.data ?? const {});
    } on DioException catch (e) {
      throw _wrapError(e, '更新分享设置失败');
    }
  }

  Future<void> deleteShare(String shareId) async {
    try {
      await _dio.delete<void>('/api/v1/shares/$shareId');
    } on DioException catch (e) {
      throw _wrapError(e, '删除分享记录失败');
    }
  }

  Future<ShareSaveResult> saveShareToNas(
    String shareId, {
    List<int> itemIds = const [],
  }) async {
    try {
      final resp = await _dio.post<Map<String, dynamic>>(
        '/api/v1/shares/$shareId/save',
        data: {
          if (itemIds.isNotEmpty) 'item_ids': itemIds,
        },
      );
      return ShareSaveResult.fromJson(resp.data ?? const {});
    } on DioException catch (e) {
      throw _wrapError(e, '一键转存到 NAS 失败');
    }
  }

  String buildShareItemStreamUrl(
    String shareId,
    int itemId, {
    bool download = false,
  }) {
    final params = <String, String>{
      'token': token.trim(),
      if (download) 'download': 'true',
    };
    return Uri.parse('$baseUrl/api/v1/shares/$shareId/items/$itemId/stream')
        .replace(queryParameters: params)
        .toString();
  }

  Future<NasTextChunk> readShareItemText(
    String shareId,
    int itemId, {
    int offset = 0,
    int limit = 512 * 1024,
  }) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        '/api/v1/shares/$shareId/items/$itemId/text',
        queryParameters: {'offset': offset, 'limit': limit},
      );
      return NasTextChunk.fromJson(resp.data ?? const {});
    } on DioException catch (e) {
      throw _wrapError(e, '读取分享文本失败');
    }
  }

  Future<void> downloadShareItemToLocal(
    String shareId,
    int itemId,
    String saveFilePath, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    try {
      final file = File(saveFilePath);
      await file.parent.create(recursive: true);
      await _dio.download(
        '/api/v1/shares/$shareId/items/$itemId/stream',
        saveFilePath,
        queryParameters: const {'download': 'true'},
        cancelToken: cancelToken,
        onReceiveProgress: onProgress,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        throw const EngineApiException('下载已取消');
      }
      throw _wrapError(e, '保存分享文件到本地失败');
    }
  }

  static EngineApiException _wrapError(DioException e, String fallback) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    if (data is Map<String, dynamic>) {
      if (data['error'] is String && (data['error'] as String).isNotEmpty) {
        return EngineApiException(data['error'] as String, statusCode: status);
      }
      if (data['detail'] is String && (data['detail'] as String).isNotEmpty) {
        return EngineApiException(data['detail'] as String, statusCode: status);
      }
    }
    if (status == 401) {
      return const EngineApiException('登录会话已失效或令牌无效，请重新登录', statusCode: 401);
    }
    if (status == 404) {
      return EngineApiException(
        '$fallback：接口不存在（404），请确认填写的是「迹忆磁匣」NAS 服务端地址（默认 8790 端口，而非《迹忆》的 8788 端口）',
        statusCode: 404,
      );
    }
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.connectionError) {
      return EngineApiException('$fallback：请检查服务地址、端口及局域网连通性', statusCode: status);
    }
    return EngineApiException('$fallback：${e.message ?? e.type.name}', statusCode: status);
  }
}

import 'package:dio/dio.dart';

import '../models/torrent_models.dart';

class EngineApiException implements Exception {
  final String message;
  final int? statusCode;

  const EngineApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class MagnetApiClient {
  MagnetApiClient({
    required this.baseUrl,
    this.authToken,
  }) : _dio = Dio(
          BaseOptions(
            baseUrl: baseUrl,
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 60),
            headers: {
              'Content-Type': 'application/json',
              if (authToken != null && authToken.trim().isNotEmpty)
                'Authorization': 'Bearer ${authToken.trim()}',
            },
          ),
        );

  final String baseUrl;
  final String? authToken;
  final Dio _dio;

  String buildTorrentStreamUrl(int torrentId, int fileId) {
    final cleanBase = baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;
    final path = '$cleanBase/api/v1/torrents/$torrentId/files/$fileId/stream';
    final token = authToken?.trim();
    if (token == null || token.isEmpty) return path;
    return '$path?token=${Uri.encodeQueryComponent(token)}';
  }

  Future<Map<String, dynamic>> health() async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>('/api/v1/health');
      return resp.data ?? const {};
    } on DioException catch (e) {
      throw _wrapError(e, '无法连接本地磁力引擎');
    }
  }

  Future<MagnetInspectResult> inspectMagnet(String magnet) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await _dio.post<Map<String, dynamic>>(
          '/api/v1/magnets/inspect',
          data: {'magnet': magnet},
          options: Options(
            receiveTimeout: const Duration(seconds: 95),
            headers: const {'Connection': 'close'},
          ),
        );
        final data = resp.data;
        if (data == null) {
          throw const EngineApiException('引擎返回空解析结果');
        }
        return MagnetInspectResult.fromJson(magnet, data);
      } on DioException catch (e) {
        final transientClose = attempt == 0 &&
            e.type == DioExceptionType.connectionError &&
            (e.message?.contains('Connection closed') ?? false);
        if (transientClose) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          continue;
        }
        throw _wrapError(e, '解析磁力链接失败');
      }
    }
    throw const EngineApiException('解析磁力链接失败，请重试');
  }

  Future<TorrentTask> addTorrent({
    required String magnet,
    List<int>? onlyFiles,
    String? outputFolder,
  }) async {
    final payload = <String, dynamic>{
      'magnet': magnet,
    };
    if (onlyFiles != null && onlyFiles.isNotEmpty) {
      payload['only_files'] = onlyFiles;
    }
    if (outputFolder != null && outputFolder.trim().isNotEmpty) {
      payload['output_folder'] = outputFolder.trim();
    }

    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await _dio.post<Map<String, dynamic>>(
          '/api/v1/torrents',
          data: payload,
          options: Options(
            receiveTimeout: const Duration(seconds: 95),
            headers: const {'Connection': 'close'},
          ),
        );
        final data = resp.data;
        if (data == null) {
          throw const EngineApiException('创建下载任务失败：返回数据为空');
        }
        return TorrentTask.fromJson(data);
      } on DioException catch (e) {
        final transientClose = attempt == 0 &&
            e.type == DioExceptionType.connectionError &&
            (e.message?.contains('Connection closed') ?? false);
        if (transientClose) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          continue;
        }
        throw _wrapError(e, '创建下载任务失败');
      }
    }
    throw const EngineApiException('创建下载任务失败，请重试');
  }

  Future<List<TorrentTask>> listTorrents() async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>('/api/v1/torrents');
      final raw = resp.data?['torrents'] as List<dynamic>? ?? const [];
      return raw
          .map((item) => TorrentTask.fromJson(item as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      throw _wrapError(e, '获取下载列表失败');
    }
  }

  Future<TorrentTaskDetail> getTorrentDetail(int id) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>('/api/v1/torrents/$id');
      final data = resp.data;
      if (data == null) {
        throw const EngineApiException('任务详情为空');
      }
      return TorrentTaskDetail.fromJson(data);
    } on DioException catch (e) {
      throw _wrapError(e, '获取任务详情失败');
    }
  }

  Future<void> pauseTorrent(int id) async {
    try {
      await _dio.post<void>('/api/v1/torrents/$id/pause');
    } on DioException catch (e) {
      throw _wrapError(e, '暂停任务失败');
    }
  }

  Future<void> resumeTorrent(int id) async {
    try {
      await _dio.post<void>('/api/v1/torrents/$id/resume');
    } on DioException catch (e) {
      throw _wrapError(e, '恢复任务失败');
    }
  }

  Future<void> reannounceTorrent(int id) async {
    try {
      await _dio.post<void>('/api/v1/torrents/$id/reannounce');
    } on DioException catch (e) {
      throw _wrapError(e, '重新搜源失败');
    }
  }

  Future<void> deleteTorrent(int id, {bool deleteFiles = false}) async {
    try {
      await _dio.delete<void>(
        '/api/v1/torrents/$id',
        queryParameters: {'delete_files': deleteFiles},
      );
    } on DioException catch (e) {
      throw _wrapError(e, '删除任务失败');
    }
  }

  EngineApiException _wrapError(DioException e, String fallback) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    if (data is Map<String, dynamic> && data['error'] is String) {
      return EngineApiException(data['error'] as String, statusCode: status);
    }
    if (e.type == DioExceptionType.receiveTimeout) {
      return const EngineApiException(
        '等待磁力元数据超时（可能是冷门/无做种资源，或当前网络 DHT 节点较少，请稍后重试）',
      );
    }
    if (e.type == DioExceptionType.connectionError) {
      return EngineApiException(
        '$fallback：与磁力引擎连接意外中断，请检查服务是否正常运行后重试',
        statusCode: status,
      );
    }
    return EngineApiException('$fallback：${e.message ?? e.type.name}', statusCode: status);
  }
}

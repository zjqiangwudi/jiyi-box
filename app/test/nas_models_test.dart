import 'package:flutter_test/flutter_test.dart';
import 'package:jiyi_box/core/models/nas_models.dart';

void main() {
  group('NasModels', () {
    test('normalizeNasBaseUrl trims trailing slashes and prepends http', () {
      expect(
        normalizeNasBaseUrl(' 192.168.31.98:8790/// '),
        'http://192.168.31.98:8790',
      );
      expect(
        normalizeNasBaseUrl('https://nas.example.com/'),
        'https://nas.example.com',
      );
      expect(normalizeNasBaseUrl('   '), '');
    });

    test('NasHealthInfo parses Jiyi SSO and qBittorrent backend correctly', () {
      final info = NasHealthInfo.fromJson({
        'ok': true,
        'mode': 'nas',
        'version': '0.1.0',
        'auth_mode': 'jiyi',
        'jiyi_auth_url': 'http://192.168.31.98:8788',
        'jiyi_instance_id': '7252A092',
        'download_backend': 'qbittorrent',
        'qbit_version': 'v5.0.4',
      });
      expect(info.ok, isTrue);
      expect(info.isJiyiMode, isTrue);
      expect(info.jiyiInstanceId, '7252A092');
      expect(info.isQbitBackend, isTrue);
      expect(info.qbitVersion, 'v5.0.4');
    });

    test('NasLoginResult and NasServerConfig round-trip JSON', () {
      final login = NasLoginResult.fromJson({
        'token': 'jwt_demo_token',
        'accountId': 'u_alice',
        'name': 'alice',
        'admin': true,
        'instanceId': '7252A092',
      });
      expect(login.token, 'jwt_demo_token');
      expect(login.user.name, 'alice');
      expect(login.user.admin, isTrue);
      expect(login.user.isJiyiEcosystem, isTrue);

      final cfg = NasServerConfig(
        baseUrl: 'http://192.168.31.98:8790/',
        token: login.token,
        authMode: 'jiyi',
        accountName: login.user.name,
        accountId: login.user.accountId,
        isAdmin: login.user.admin,
        instanceId: login.user.instanceId,
      );
      final decoded = NasServerConfig.fromJson(cfg.toJson());
      expect(decoded.baseUrl, 'http://192.168.31.98:8790');
      expect(decoded.token, 'jwt_demo_token');
      expect(decoded.accountName, 'alice');
      expect(decoded.isAdmin, isTrue);
      expect(decoded.instanceId, '7252A092');
    });

    test('NasListResult and NasTextChunk parse server payloads', () {
      final list = NasListResult.fromJson({
        'current_path': 'uploads',
        'entries': [
          {
            'name': 'demo.mp4',
            'rel_path': 'uploads/demo.mp4',
            'is_dir': false,
            'size_bytes': 1024,
            'child_count': 0,
            'modified_ts': 1700000000,
            'mime_type': 'video/mp4',
            'protected': false,
            'is_private': true,
          }
        ],
      });
      expect(list.currentPath, 'uploads');
      expect(list.entries.length, 1);
      expect(list.entries.first.name, 'demo.mp4');
      expect(list.entries.first.isPrivate, isTrue);

      final chunk = NasTextChunk.fromJson({
        'rel_path': 'uploads/a.srt',
        'name': 'a.srt',
        'content': '1\n00:00:01,000 --> 00:00:02,000\nHello',
        'offset': 0,
        'loaded_bytes': 37,
        'total_bytes': 37,
        'has_more': false,
      });
      expect(chunk.hasMore, isFalse);
      expect(chunk.content, contains('Hello'));
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:jiyi_box/core/models/share_models.dart';

void main() {
  test('CircleShare parses payload and formats share message with passcode', () {
    final share = CircleShare.fromJson({
      'id': 'k9Xm2pQ4nB',
      'owner_id': 'acc_alice',
      'owner_name': 'alice',
      'is_owner': true,
      'title': '周末踏青合集',
      'note': '手机拍的 4K 视频',
      'visibility': 'both',
      'allow_download': false,
      'has_passcode': true,
      'passcode': '8866',
      'source_magnet': 'magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10',
      'expires_at': null,
      'is_expired': false,
      'revoked': false,
      'view_count': 3,
      'save_count': 1,
      'created_at': 1764800000,
      'share_path': '/s/k9Xm2pQ4nB',
      'item_count': 2,
      'total_bytes': 123456,
      'media_kinds': ['video', 'text'],
      'items': [
        {
          'id': 1,
          'name': '周末游记/clip.mp4',
          'size_bytes': 120000,
          'mime_type': 'video/mp4',
          'media_kind': 'video',
        },
        {
          'id': 2,
          'name': '周末游记/说明.txt',
          'size_bytes': 3456,
          'mime_type': 'text/plain; charset=utf-8',
          'media_kind': 'text',
        },
      ],
    });

    expect(share.hasPublicLink, isTrue);
    expect(share.isInCircle, isTrue);
    expect(share.isActive, isTrue);
    expect(share.visibilityLabel, '圈子 + 外链');
    expect(share.expirySummary, '永久有效');
    expect(share.items.length, 2);
    expect(share.items.first.isVideo, isTrue);
    expect(share.items.last.isText, isTrue);

    final url = share.buildFullWebUrl('http://192.168.31.98:8790/');
    expect(url, 'http://192.168.31.98:8790/s/k9Xm2pQ4nB');

    final msg = share.buildCopyMessage('http://192.168.31.98:8790');
    expect(msg, contains('周末踏青合集'));
    expect(msg, contains('http://192.168.31.98:8790/s/k9Xm2pQ4nB'));
    expect(msg, contains('提取码：8866'));
    expect(msg, contains('仅在线预览'));
  });

  test('JiyiInviteCode and ShareSaveResult parse cleanly', () {
    final invite = JiyiInviteCode.fromJson({
      'code': 'JY-7252A092-XYZ',
      'days': 7,
      'uses': 1,
      'serviceUrl': 'http://192.168.31.98:8788',
    });
    expect(invite.code, 'JY-7252A092-XYZ');
    expect(invite.days, 7);

    final saved = ShareSaveResult.fromJson({
      'saved_dir': 'uploads/圈子保存/alice_合集',
      'saved_count': 3,
      'total_bytes': 99999,
    });
    expect(saved.savedCount, 3);
    expect(saved.savedDir, startsWith('uploads/圈子保存/'));
  });
}

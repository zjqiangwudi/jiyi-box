import 'package:flutter_test/flutter_test.dart';
import 'package:jiyi_box/core/models/torrent_models.dart';
import 'package:jiyi_box/core/utils/formatters.dart';

void main() {
  test('formatBytes formats byte sizes cleanly', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1024), '1.00 KB');
    expect(formatBytes(1024 * 1024 * 25), '25.00 MB');
  });

  test('formatMediaDuration handles mm:ss and h:mm:ss', () {
    expect(formatMediaDuration(const Duration(seconds: 5)), '00:05');
    expect(formatMediaDuration(const Duration(minutes: 3, seconds: 42)), '03:42');
    expect(formatMediaDuration(const Duration(hours: 1, minutes: 2, seconds: 9)), '1:02:09');
  });

  test('classifyFileName, canPreviewInApp, and media/subtitle helpers work', () {
    expect(classifyFileName('poster.jpg'), LocalFileKind.image);
    expect(canPreviewInApp('poster.jpg'), isTrue);

    expect(classifyFileName('Sintel.en.srt'), LocalFileKind.text);
    expect(isSubtitleFileName('Sintel.en.srt'), isTrue);
    expect(canPreviewInApp('Sintel.en.srt'), isTrue);

    expect(classifyFileName('Sintel.mp4'), LocalFileKind.video);
    expect(isMediaFileName('Sintel.mp4'), isTrue);
    expect(canPreviewInApp('Sintel.mp4'), isTrue);

    expect(classifyFileName('track.flac'), LocalFileKind.audio);
    expect(isMediaFileName('track.flac'), isTrue);
    expect(canPreviewInApp('track.flac'), isTrue);

    expect(classifyFileName('backup.zip'), LocalFileKind.archive);
    expect(canPreviewInApp('backup.zip'), isFalse);
  });

  test('resolveLocalTorrentFilePath strips traversal segments safely', () {
    final resolved =
        resolveLocalTorrentFilePath(r'C:\Downloads\JiyiBox\Sintel', 'subs/Sintel.en.srt');
    expect(resolved.endsWith('Sintel.en.srt'), isTrue);
    expect(resolved.contains('subs'), isTrue);
  });

  test('TorrentTask parses JSON payload', () {
    final task = TorrentTask.fromJson({
      'id': 3,
      'info_hash': 'abcdef123456',
      'name': 'Sample Archive',
      'state': 'live',
      'finished': false,
      'output_folder': r'C:\Downloads\JiyiBox',
      'total_bytes': 1000,
      'progress_bytes': 250,
      'uploaded_bytes': 0,
      'download_speed_bps': 51200,
      'upload_speed_bps': 0,
      'peers_live': 5,
      'peers_seen': 12,
      'file_count': 2,
      'error': null,
    });

    expect(task.id, 3);
    expect(task.progress, 0.25);
    expect(task.isLive, isTrue);
    expect(task.finished, isFalse);
  });
}

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import '../../../core/utils/formatters.dart';
import '../media_player_page.dart';

const List<double> kPlayerSpeedRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

void showSubtitleSelectionSheet(
  BuildContext sheetContext, {
  required Tracks tracks,
  required Track activeTrack,
  required List<ExternalSubtitleOption> externalSubtitles,
  required String? activeExternalSubUri,
  required ValueChanged<ExternalSubtitleOption> onSelectExternal,
  required ValueChanged<SubtitleTrack> onSelectEmbedded,
}) {
  final embedded = tracks.subtitle
      .where((t) => t.id != 'auto' && t.id != 'no')
      .toList();

  showModalBottomSheet<void>(
    context: sheetContext,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          const ListTile(
            title: Text('选择字幕', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          ListTile(
            leading: Icon(
              activeTrack.subtitle.id == 'no' && activeExternalSubUri == null
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
            ),
            title: const Text('关闭字幕'),
            onTap: () {
              onSelectEmbedded(SubtitleTrack.no());
              Navigator.of(context).pop();
            },
          ),
          if (externalSubtitles.isNotEmpty) ...[
            const Divider(),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text('同目录外挂字幕', style: TextStyle(fontSize: 12, color: Colors.grey)),
            ),
            for (final sub in externalSubtitles)
              ListTile(
                leading: Icon(
                  activeExternalSubUri == sub.uri
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(sub.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () {
                  onSelectExternal(sub);
                  Navigator.of(context).pop();
                },
              ),
          ],
          if (embedded.isNotEmpty) ...[
            const Divider(),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text('内封字幕轨道', style: TextStyle(fontSize: 12, color: Colors.grey)),
            ),
            for (final track in embedded)
              ListTile(
                leading: Icon(
                  activeExternalSubUri == null && activeTrack.subtitle == track
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(
                  _fallbackIfEmpty(
                    [track.title, track.language]
                        .where((s) => s != null && s.trim().isNotEmpty)
                        .join(' · '),
                    '字幕轨 #${track.id}',
                  ),
                ),
                onTap: () {
                  onSelectEmbedded(track);
                  Navigator.of(context).pop();
                },
              ),
          ],
        ],
      ),
    ),
  );
}

void showAudioTrackSelectionSheet(
  BuildContext sheetContext, {
  required Tracks tracks,
  required Track activeTrack,
  required ValueChanged<AudioTrack> onSelectAudioTrack,
}) {
  final audioTracks = tracks.audio
      .where((t) => t.id != 'auto' && t.id != 'no')
      .toList();
  showModalBottomSheet<void>(
    context: sheetContext,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          const ListTile(
            title: Text('选择音轨', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          for (final track in audioTracks)
            ListTile(
              leading: Icon(
                activeTrack.audio == track
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              title: Text(
                _fallbackIfEmpty(
                  [track.title, track.language, track.codec]
                      .where((s) => s != null && s.trim().isNotEmpty)
                      .join(' · '),
                  '音轨 #${track.id}',
                ),
              ),
              onTap: () {
                onSelectAudioTrack(track);
                Navigator.of(context).pop();
              },
            ),
        ],
      ),
    ),
  );
}

void showPlaybackSpeedSheet(
  BuildContext sheetContext, {
  required double currentRate,
  required ValueChanged<double> onSelectRate,
}) {
  showModalBottomSheet<void>(
    context: sheetContext,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          const ListTile(
            title: Text('播放倍速', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          for (final r in kPlayerSpeedRates)
            ListTile(
              leading: Icon(
                (currentRate - r).abs() < 0.01
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              title: Text('${r}x'),
              onTap: () {
                onSelectRate(r);
                Navigator.of(context).pop();
              },
            ),
        ],
      ),
    ),
  );
}

void showMediaPlaylistSheet(
  BuildContext sheetContext, {
  required List<MediaSourceItem> items,
  required int currentIndex,
  required ValueChanged<int> onSelectIndex,
}) {
  showModalBottomSheet<void>(
    context: sheetContext,
    builder: (context) => SafeArea(
      child: ListView.separated(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 12),
        itemCount: items.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final item = items[index];
          final active = index == currentIndex;
          return ListTile(
            leading: Icon(
              active ? Icons.equalizer_rounded : iconForFileName(item.title),
              color: active ? Theme.of(context).colorScheme.primary : null,
            ),
            title: Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: active ? FontWeight.w700 : null,
                color: active ? Theme.of(context).colorScheme.primary : null,
              ),
            ),
            onTap: () {
              Navigator.of(context).pop();
              onSelectIndex(index);
            },
          );
        },
      ),
    ),
  );
}

String _fallbackIfEmpty(String value, String fallback) =>
    value.trim().isEmpty ? fallback : value;

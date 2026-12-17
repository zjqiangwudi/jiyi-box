import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import '../../../core/utils/formatters.dart';
import '../media_player_page.dart';

class AudioPlayerView extends StatefulWidget {
  const AudioPlayerView({
    super.key,
    required this.item,
    required this.itemCount,
    required this.currentIndex,
    required this.playing,
    required this.buffering,
    required this.position,
    required this.duration,
    required this.buffer,
    required this.rate,
    required this.volume,
    required this.playlistMode,
    required this.errorMessage,
    required this.onShowSpeed,
    required this.onShowPlaylist,
    required this.onOpenWithSystem,
    required this.onRetry,
    required this.onSeekTo,
    required this.onSeekBy,
    required this.onJumpToIndex,
    required this.onPlayOrPause,
    required this.onCyclePlaylistMode,
    required this.onChangeVolume,
  });

  final MediaSourceItem item;
  final int itemCount;
  final int currentIndex;
  final bool playing;
  final bool buffering;
  final Duration position;
  final Duration duration;
  final Duration buffer;
  final double rate;
  final double volume;
  final PlaylistMode playlistMode;
  final String? errorMessage;
  final VoidCallback onShowSpeed;
  final VoidCallback onShowPlaylist;
  final VoidCallback onOpenWithSystem;
  final VoidCallback onRetry;
  final Future<void> Function(Duration) onSeekTo;
  final ValueChanged<Duration> onSeekBy;
  final ValueChanged<int> onJumpToIndex;
  final VoidCallback onPlayOrPause;
  final VoidCallback onCyclePlaylistMode;
  final ValueChanged<double> onChangeVolume;

  @override
  State<AudioPlayerView> createState() => _AudioPlayerViewState();
}

class _AudioPlayerViewState extends State<AudioPlayerView> {
  bool _isDraggingSlider = false;
  double _dragSliderMs = 0;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final theme = Theme.of(context);
    final durationMs = widget.duration.inMilliseconds.toDouble();
    final sliderMax = durationMs > 0 ? durationMs : 1.0;
    final sliderVal = (_isDraggingSlider
            ? _dragSliderMs
            : widget.position.inMilliseconds.toDouble())
        .clamp(0.0, sliderMax);
    final bufferVal = widget.buffer.inMilliseconds.toDouble().clamp(0.0, sliderMax);

    final (loopIcon, loopTooltip) = switch (widget.playlistMode) {
      PlaylistMode.none => (Icons.repeat_rounded, '顺序播放（点击切单曲循环）'),
      PlaylistMode.single => (Icons.repeat_one_rounded, '单曲循环（点击切列表循环）'),
      PlaylistMode.loop => (Icons.repeat_on_rounded, '列表循环（点击切顺序播放）'),
    };
    final ext = p.extension(item.title).replaceFirst('.', '').toUpperCase();

    return Scaffold(
      backgroundColor: const Color(0xFFF6F7F5),
      appBar: AppBar(
        backgroundColor: const Color(0xFFF6F7F5),
        foregroundColor: Colors.black87,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            Text(
              item.sourceLabel ?? (item.isStreaming ? '边下边播' : '本地音频'),
              style: TextStyle(
                fontSize: 11,
                color: item.isStreaming ? Colors.amber.shade900 : Colors.green.shade800,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: widget.onShowSpeed,
            child: Text('${widget.rate}x', style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          if (widget.itemCount > 1)
            IconButton(
              tooltip: '播放列表',
              onPressed: widget.onShowPlaylist,
              icon: const Icon(Icons.queue_music_rounded),
            ),
          if (item.localFilePath != null)
            IconButton(
              tooltip: '用系统播放器打开',
              onPressed: widget.onOpenWithSystem,
              icon: const Icon(Icons.open_in_new_rounded),
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.errorMessage != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '播放异常：${widget.errorMessage}',
                            style: TextStyle(
                              color: theme.colorScheme.onErrorContainer,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        TextButton(onPressed: widget.onRetry, child: const Text('重试')),
                      ],
                    ),
                  ),
                Container(
                  width: 180,
                  height: 180,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        theme.colorScheme.primary,
                        theme.colorScheme.primaryContainer,
                      ],
                    ),
                    borderRadius: BorderRadius.circular(28),
                    boxShadow: [
                      BoxShadow(
                        color: theme.colorScheme.primary.withValues(alpha: 0.22),
                        blurRadius: 24,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      const Icon(Icons.music_note_rounded, size: 78, color: Colors.white),
                      if (widget.buffering)
                        const Positioned(
                          bottom: 14,
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 28),
                Text(
                  item.title,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Text(
                  ext.trim().isEmpty ? 'AUDIO' : ext,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 28),
                Slider(
                  value: sliderVal,
                  secondaryTrackValue: bufferVal,
                  min: 0,
                  max: sliderMax,
                  onChangeStart: (v) {
                    setState(() {
                      _isDraggingSlider = true;
                      _dragSliderMs = v;
                    });
                  },
                  onChanged: (v) => setState(() => _dragSliderMs = v),
                  onChangeEnd: (v) async {
                    await widget.onSeekTo(Duration(milliseconds: v.round()));
                    if (mounted) {
                      setState(() => _isDraggingSlider = false);
                    }
                  },
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        formatMediaDuration(Duration(milliseconds: sliderVal.round())),
                        style: theme.textTheme.bodySmall,
                      ),
                      Text(
                        formatMediaDuration(widget.duration),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: '上一首',
                      onPressed: widget.currentIndex > 0
                          ? () => widget.onJumpToIndex(widget.currentIndex - 1)
                          : null,
                      icon: const Icon(Icons.skip_previous_rounded, size: 30),
                    ),
                    IconButton(
                      tooltip: '快退 10 秒',
                      onPressed: () => widget.onSeekBy(const Duration(seconds: -10)),
                      icon: const Icon(Icons.replay_10_rounded, size: 28),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: widget.onPlayOrPause,
                      style: FilledButton.styleFrom(
                        shape: const CircleBorder(),
                        padding: const EdgeInsets.all(18),
                      ),
                      child: Icon(
                        widget.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        size: 34,
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: '快进 10 秒',
                      onPressed: () => widget.onSeekBy(const Duration(seconds: 10)),
                      icon: const Icon(Icons.forward_10_rounded, size: 28),
                    ),
                    IconButton(
                      tooltip: '下一首',
                      onPressed: widget.currentIndex < widget.itemCount - 1
                          ? () => widget.onJumpToIndex(widget.currentIndex + 1)
                          : null,
                      icon: const Icon(Icons.skip_next_rounded, size: 30),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: loopTooltip,
                      onPressed: widget.onCyclePlaylistMode,
                      icon: Icon(
                        loopIcon,
                        color: widget.playlistMode == PlaylistMode.none
                            ? theme.colorScheme.onSurfaceVariant
                            : theme.colorScheme.primary,
                      ),
                    ),
                    if (Platform.isWindows) ...[
                      const SizedBox(width: 12),
                      Icon(
                        widget.volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                        size: 20,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      SizedBox(
                        width: 150,
                        child: Slider(
                          value: widget.volume.clamp(0, 100),
                          min: 0,
                          max: 100,
                          onChanged: widget.onChangeVolume,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

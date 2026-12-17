import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../media_player_page.dart';

class ImmersiveVideoPlayerView extends StatelessWidget {
  const ImmersiveVideoPlayerView({
    super.key,
    required this.videoController,
    required this.currentItem,
    required this.itemCount,
    required this.tracks,
    required this.hasExternalSubtitles,
    required this.rate,
    required this.videoFit,
    required this.buffering,
    required this.position,
    required this.errorMessage,
    required this.onShowSpeed,
    required this.onShowSubtitles,
    required this.onShowAudioTracks,
    required this.onShowPlaylist,
    required this.onToggleFit,
    required this.onToggleAndroidLandscape,
    required this.onOpenWithSystem,
    required this.onRetry,
  });

  final VideoController videoController;
  final MediaSourceItem currentItem;
  final int itemCount;
  final Tracks tracks;
  final bool hasExternalSubtitles;
  final double rate;
  final BoxFit videoFit;
  final bool buffering;
  final Duration position;
  final String? errorMessage;
  final ValueChanged<BuildContext> onShowSpeed;
  final ValueChanged<BuildContext> onShowSubtitles;
  final ValueChanged<BuildContext> onShowAudioTracks;
  final ValueChanged<BuildContext> onShowPlaylist;
  final VoidCallback onToggleFit;
  final ValueChanged<bool> onToggleAndroidLandscape;
  final VoidCallback onOpenWithSystem;
  final VoidCallback onRetry;

  List<Widget> _buildTopBar(BuildContext rootContext, {required bool isDesktop}) {
    final hasMultipleAudioTracks =
        tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').length > 1;
    final hasSubtitles = hasExternalSubtitles ||
        tracks.subtitle.any((t) => t.id != 'auto' && t.id != 'no');

    return [
      Builder(
        builder: (btnCtx) => IconButton(
          tooltip: '返回',
          color: Colors.white,
          onPressed: () {
            if (isFullscreen(btnCtx)) {
              exitFullscreen(btnCtx);
            } else {
              Navigator.of(rootContext).maybePop();
            }
          },
          icon: const Icon(Icons.arrow_back_rounded),
        ),
      ),
      const SizedBox(width: 4),
      Expanded(
        child: Row(
          children: [
            Flexible(
              child: Text(
                currentItem.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  shadows: [Shadow(blurRadius: 4, color: Colors.black54)],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: (currentItem.isStreaming
                        ? Colors.amber.shade700
                        : Colors.green.shade700)
                    .withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                currentItem.badgeText,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
      Builder(
        builder: (btnCtx) => TextButton(
          onPressed: () => onShowSpeed(btnCtx),
          style: TextButton.styleFrom(
            foregroundColor: Colors.white,
            minimumSize: const Size(44, 36),
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          child: Text(
            '${rate}x',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
        ),
      ),
      if (hasSubtitles)
        Builder(
          builder: (btnCtx) => IconButton(
            tooltip: '字幕',
            color: Colors.white,
            onPressed: () => onShowSubtitles(btnCtx),
            icon: const Icon(Icons.subtitles_outlined, size: 22),
          ),
        ),
      if (hasMultipleAudioTracks)
        Builder(
          builder: (btnCtx) => IconButton(
            tooltip: '切换音轨',
            color: Colors.white,
            onPressed: () => onShowAudioTracks(btnCtx),
            icon: const Icon(Icons.audiotrack_outlined, size: 22),
          ),
        ),
      IconButton(
        tooltip: videoFit == BoxFit.contain ? '切换铺满屏幕' : '切换适应画面',
        color: Colors.white,
        onPressed: onToggleFit,
        icon: Icon(
          videoFit == BoxFit.contain ? Icons.fit_screen_outlined : Icons.aspect_ratio_rounded,
          size: 22,
        ),
      ),
      if (itemCount > 1)
        Builder(
          builder: (btnCtx) => IconButton(
            tooltip: '播放列表',
            color: Colors.white,
            onPressed: () => onShowPlaylist(btnCtx),
            icon: const Icon(Icons.queue_music_rounded, size: 22),
          ),
        ),
      if (currentItem.localFilePath != null && isDesktop)
        IconButton(
          tooltip: '用系统播放器打开',
          color: Colors.white,
          onPressed: onOpenWithSystem,
          icon: const Icon(Icons.open_in_new_rounded, size: 20),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final isLandscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final overlayPadding = EdgeInsets.only(
      left: viewPadding.left,
      right: viewPadding.right,
      top: viewPadding.top,
      bottom: viewPadding.bottom,
    );

    final mobileTopBar = _buildTopBar(context, isDesktop: false);
    final desktopTopBar = _buildTopBar(context, isDesktop: true);

    final mobileBottomBar = <Widget>[
      const MaterialPositionIndicator(),
      const Spacer(),
      if (Platform.isAndroid)
        IconButton(
          tooltip: isLandscape ? '切回竖屏' : '横屏全屏',
          color: Colors.white,
          onPressed: () => onToggleAndroidLandscape(isLandscape),
          icon: Icon(
            isLandscape ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
            size: 26,
          ),
        )
      else
        const MaterialFullscreenButton(),
    ];

    final mobileTheme = MaterialVideoControlsThemeData(
      displaySeekBar: true,
      automaticallyImplySkipNextButton: itemCount > 1,
      automaticallyImplySkipPreviousButton: itemCount > 1,
      volumeGesture: true,
      brightnessGesture: true,
      seekGesture: true,
      gesturesEnabledWhileControlsVisible: true,
      seekOnDoubleTap: true,
      seekOnDoubleTapEnabledWhileControlsVisible: true,
      speedUpOnLongPress: true,
      speedUpFactor: 2.0,
      visibleOnMount: true,
      controlsHoverDuration: const Duration(seconds: 3),
      controlsTransitionDuration: const Duration(milliseconds: 250),
      backdropColor: const Color(0x55000000),
      padding: overlayPadding,
      topButtonBar: mobileTopBar,
      topButtonBarMargin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      bottomButtonBar: mobileBottomBar,
      bottomButtonBarMargin: const EdgeInsets.only(left: 16, right: 8, bottom: 24),
      seekBarMargin: const EdgeInsets.only(left: 16, right: 16, bottom: 16),
      seekBarPositionColor: const Color(0xFF4CAF7D),
      seekBarThumbColor: const Color(0xFF4CAF7D),
      seekBarBufferColor: const Color(0x66FFFFFF),
      shiftSubtitlesOnControlsVisibilityChange: true,
    );

    final desktopTheme = MaterialDesktopVideoControlsThemeData(
      displaySeekBar: true,
      automaticallyImplySkipNextButton: itemCount > 1,
      automaticallyImplySkipPreviousButton: itemCount > 1,
      toggleFullscreenOnDoublePress: true,
      playAndPauseOnTap: true,
      modifyVolumeOnScroll: true,
      hideMouseOnControlsRemoval: true,
      visibleOnMount: true,
      controlsHoverDuration: const Duration(seconds: 3),
      controlsTransitionDuration: const Duration(milliseconds: 200),
      topButtonBar: desktopTopBar,
      topButtonBarMargin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      bottomButtonBar: const [
        MaterialDesktopSkipPreviousButton(),
        MaterialDesktopPlayOrPauseButton(),
        MaterialDesktopSkipNextButton(),
        MaterialDesktopVolumeButton(),
        MaterialDesktopPositionIndicator(),
        Spacer(),
        MaterialDesktopFullscreenButton(),
      ],
      seekBarPositionColor: const Color(0xFF4CAF7D),
      seekBarThumbColor: const Color(0xFF4CAF7D),
      seekBarBufferColor: const Color(0x66FFFFFF),
      shiftSubtitlesOnControlsVisibilityChange: true,
    );

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          MaterialVideoControlsTheme(
            normal: mobileTheme,
            fullscreen: mobileTheme,
            child: MaterialDesktopVideoControlsTheme(
              normal: desktopTheme,
              fullscreen: desktopTheme,
              child: Video(
                controller: videoController,
                fit: videoFit,
                fill: Colors.black,
                controls: AdaptiveVideoControls,
              ),
            ),
          ),
          if (buffering && position == Duration.zero && errorMessage == null)
            IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5),
                      const SizedBox(height: 10),
                      Text(
                        currentItem.isStreaming ? '正在缓冲磁力流数据…' : '正在加载视频…',
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (errorMessage != null)
            Positioned(
              top: viewPadding.top + 56,
              left: 20,
              right: 20,
              child: Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 560),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.red.shade900.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '播放异常：$errorMessage',
                          style: const TextStyle(color: Colors.white, fontSize: 12),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      TextButton(
                        onPressed: onRetry,
                        child: const Text('重试', style: TextStyle(color: Colors.white)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

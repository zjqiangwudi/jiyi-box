import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import '../../core/utils/local_opener.dart';
import 'widgets/audio_player_view.dart';
import 'widgets/player_sheets.dart';
import 'widgets/video_player_view.dart';

class MediaSourceItem {
  final String title;
  final String uri;
  final bool isAudio;
  final bool isStreaming;
  final String? localFilePath;
  final String? sourceLabel;

  const MediaSourceItem({
    required this.title,
    required this.uri,
    required this.isAudio,
    this.isStreaming = false,
    this.localFilePath,
    this.sourceLabel,
  });

  String get badgeText => sourceLabel ?? (isStreaming ? '边下边播' : '本地');
}

class ExternalSubtitleOption {
  final String label;
  final String uri;

  const ExternalSubtitleOption({
    required this.label,
    required this.uri,
  });
}

class MediaPlayerPage extends StatefulWidget {
  const MediaPlayerPage({
    super.key,
    required this.items,
    this.initialIndex = 0,
    this.externalSubtitles = const [],
  });

  final List<MediaSourceItem> items;
  final int initialIndex;
  final List<ExternalSubtitleOption> externalSubtitles;

  @override
  State<MediaPlayerPage> createState() => _MediaPlayerPageState();
}

class _MediaPlayerPageState extends State<MediaPlayerPage> {
  late final Player _player;
  late final VideoController _videoController;
  final List<StreamSubscription<dynamic>> _subs = [];

  late int _currentIndex;
  bool _playing = false;
  bool _buffering = true;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _buffer = Duration.zero;
  double _rate = 1.0;
  double _volume = 100.0;
  BoxFit _videoFit = BoxFit.contain;
  PlaylistMode _playlistMode = PlaylistMode.none;
  Tracks _tracks = const Tracks();
  Track _activeTrack = const Track();
  String? _activeExternalSubUri;
  String? _errorMessage;
  bool _orientationLockedLandscape = false;

  MediaSourceItem get _currentItem => widget.items[_currentIndex];

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex.clamp(0, widget.items.length - 1);

    if (!_currentItem.isAudio && Platform.isAndroid) {
      _enterAndroidImmersive();
    }

    _player = Player(
      configuration: const PlayerConfiguration(
        title: '迹忆磁匣播放器',
      ),
    );
    _videoController = VideoController(_player);

    _subs.addAll([
      _player.stream.playing.listen((v) {
        if (mounted) setState(() => _playing = v);
      }),
      _player.stream.buffering.listen((v) {
        if (mounted) setState(() => _buffering = v);
      }),
      _player.stream.position.listen((v) {
        if (mounted) setState(() => _position = v);
      }),
      _player.stream.duration.listen((v) {
        if (mounted) setState(() => _duration = v);
      }),
      _player.stream.buffer.listen((v) {
        if (mounted) setState(() => _buffer = v);
      }),
      _player.stream.rate.listen((v) {
        if (mounted) setState(() => _rate = v);
      }),
      _player.stream.volume.listen((v) {
        if (mounted) setState(() => _volume = v);
      }),
      _player.stream.tracks.listen((v) {
        if (mounted) setState(() => _tracks = v);
      }),
      _player.stream.track.listen((v) {
        if (mounted) setState(() => _activeTrack = v);
      }),
      _player.stream.playlist.listen((playlist) {
        if (!mounted) return;
        final idx = playlist.index;
        if (idx >= 0 && idx < widget.items.length && idx != _currentIndex) {
          setState(() {
            _currentIndex = idx;
            _activeExternalSubUri = null;
          });
          _tryAutoAttachSubtitle();
        }
      }),
      _player.stream.error.listen((err) {
        if (mounted && err.trim().isNotEmpty) {
          setState(() => _errorMessage = err);
        }
      }),
    ]);

    _openPlaylist();
  }

  Future<void> _enterAndroidImmersive() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  Future<void> _restoreSystemUi() async {
    if (!Platform.isAndroid) return;
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
  }

  Future<void> _toggleAndroidLandscape(bool currentlyLandscape) async {
    if (!Platform.isAndroid) return;
    if (currentlyLandscape) {
      setState(() => _orientationLockedLandscape = false);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
      Future<void>.delayed(const Duration(milliseconds: 600), () {
        if (mounted && !_orientationLockedLandscape) {
          SystemChrome.setPreferredOrientations(DeviceOrientation.values);
        }
      });
    } else {
      setState(() => _orientationLockedLandscape = true);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    await _enterAndroidImmersive();
  }

  Future<void> _openPlaylist() async {
    setState(() {
      _errorMessage = null;
      _buffering = true;
    });
    final playlist = Playlist(
      widget.items.map((item) => Media(item.uri)).toList(),
      index: _currentIndex,
    );
    await _player.open(playlist, play: true);
    await _tryAutoAttachSubtitle();
  }

  Future<void> _tryAutoAttachSubtitle() async {
    if (_currentItem.isAudio || widget.externalSubtitles.isEmpty) return;
    final stem = p.basenameWithoutExtension(_currentItem.title).toLowerCase();
    ExternalSubtitleOption? preferred;

    for (final sub in widget.externalSubtitles) {
      final lower = sub.label.toLowerCase();
      if (lower.contains(stem) &&
          (lower.contains('.zh') || lower.contains('chs') || lower.contains('cht'))) {
        preferred = sub;
        break;
      }
    }
    preferred ??= widget.externalSubtitles.cast<ExternalSubtitleOption?>().firstWhere(
          (sub) => sub!.label.toLowerCase().contains(stem),
          orElse: () => null,
        );

    if (preferred != null) {
      await _selectExternalSubtitle(preferred);
    }
  }

  Future<void> _selectExternalSubtitle(ExternalSubtitleOption option) async {
    await _player.setSubtitleTrack(
      SubtitleTrack.uri(option.uri, title: option.label),
    );
    if (mounted) {
      setState(() => _activeExternalSubUri = option.uri);
    }
  }

  Future<void> _selectEmbeddedSubtitle(SubtitleTrack track) async {
    await _player.setSubtitleTrack(track);
    if (mounted) {
      setState(() => _activeExternalSubUri = null);
    }
  }

  Future<void> _jumpToIndex(int index) async {
    if (index < 0 || index >= widget.items.length) return;
    setState(() {
      _currentIndex = index;
      _activeExternalSubUri = null;
      _errorMessage = null;
    });
    await _player.jump(index);
    await _tryAutoAttachSubtitle();
  }

  Future<void> _seekBy(Duration delta) async {
    final targetMs = (_position + delta).inMilliseconds.clamp(
          0,
          _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 1 << 30,
        );
    await _player.seek(Duration(milliseconds: targetMs));
  }

  Future<void> _cyclePlaylistMode() async {
    final next = switch (_playlistMode) {
      PlaylistMode.none => PlaylistMode.single,
      PlaylistMode.single => PlaylistMode.loop,
      PlaylistMode.loop => PlaylistMode.none,
    };
    await _player.setPlaylistMode(next);
    if (mounted) setState(() => _playlistMode = next);
  }

  Future<void> _openWithSystem() async {
    final localPath = _currentItem.localFilePath;
    if (localPath == null) return;
    try {
      await _player.pause();
      await LocalOpener.openFileWithSystem(localPath);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  void _openSubtitleSheet(BuildContext sheetContext) {
    showSubtitleSelectionSheet(
      sheetContext,
      tracks: _tracks,
      activeTrack: _activeTrack,
      externalSubtitles: widget.externalSubtitles,
      activeExternalSubUri: _activeExternalSubUri,
      onSelectExternal: _selectExternalSubtitle,
      onSelectEmbedded: _selectEmbeddedSubtitle,
    );
  }

  void _openAudioTrackSheet(BuildContext sheetContext) {
    showAudioTrackSelectionSheet(
      sheetContext,
      tracks: _tracks,
      activeTrack: _activeTrack,
      onSelectAudioTrack: (t) => _player.setAudioTrack(t),
    );
  }

  void _openSpeedSheet(BuildContext sheetContext) {
    showPlaybackSpeedSheet(
      sheetContext,
      currentRate: _rate,
      onSelectRate: (r) => _player.setRate(r),
    );
  }

  void _openPlaylistSheet(BuildContext sheetContext) {
    showMediaPlaylistSheet(
      sheetContext,
      items: widget.items,
      currentIndex: _currentIndex,
      onSelectIndex: _jumpToIndex,
    );
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    if (!_currentItem.isAudio) {
      _restoreSystemUi();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_currentItem.isAudio) {
      return AudioPlayerView(
        item: _currentItem,
        itemCount: widget.items.length,
        currentIndex: _currentIndex,
        playing: _playing,
        buffering: _buffering,
        position: _position,
        duration: _duration,
        buffer: _buffer,
        rate: _rate,
        volume: _volume,
        playlistMode: _playlistMode,
        errorMessage: _errorMessage,
        onShowSpeed: () => _openSpeedSheet(context),
        onShowPlaylist: () => _openPlaylistSheet(context),
        onOpenWithSystem: _openWithSystem,
        onRetry: _openPlaylist,
        onSeekTo: (target) async {
          await _player.seek(target);
          if (mounted) {
            setState(() => _position = target);
          }
        },
        onSeekBy: _seekBy,
        onJumpToIndex: _jumpToIndex,
        onPlayOrPause: () => _player.playOrPause(),
        onCyclePlaylistMode: _cyclePlaylistMode,
        onChangeVolume: (v) => _player.setVolume(v),
      );
    }

    return ImmersiveVideoPlayerView(
      videoController: _videoController,
      currentItem: _currentItem,
      itemCount: widget.items.length,
      tracks: _tracks,
      hasExternalSubtitles: widget.externalSubtitles.isNotEmpty,
      rate: _rate,
      videoFit: _videoFit,
      buffering: _buffering,
      position: _position,
      errorMessage: _errorMessage,
      onShowSpeed: _openSpeedSheet,
      onShowSubtitles: _openSubtitleSheet,
      onShowAudioTracks: _openAudioTrackSheet,
      onShowPlaylist: _openPlaylistSheet,
      onToggleFit: () {
        setState(() {
          _videoFit = _videoFit == BoxFit.contain ? BoxFit.cover : BoxFit.contain;
        });
      },
      onToggleAndroidLandscape: _toggleAndroidLandscape,
      onOpenWithSystem: _openWithSystem,
      onRetry: _openPlaylist,
    );
  }
}

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/utils/formatters.dart';
import '../../core/utils/local_opener.dart';
import 'image_viewer_page.dart';
import 'media_player_page.dart';
import 'text_viewer_page.dart';

/// Opens a local file with the best experience:
/// - Images -> built-in zoom/swipe ImageViewerPage
/// - Text/subtitles/code -> built-in chunked TextViewerPage
/// - Video/Audio -> built-in media_kit MediaPlayerPage (with sibling playlist & subtitles)
/// - PDF/Archive/Other -> OS default application
Future<void> openLocalFileSmart(
  BuildContext context,
  String filePath, {
  List<String>? siblingFiles,
}) async {
  final file = File(filePath);
  if (!await file.exists()) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('文件尚未落盘或已被移动：${p.basename(filePath)}'),
        backgroundColor: Theme.of(context).colorScheme.error,
      ),
    );
    return;
  }

  final kind = classifyFileName(filePath);

  if (kind == LocalFileKind.image) {
    final images = <String>[];
    if (siblingFiles != null && siblingFiles.isNotEmpty) {
      for (final s in siblingFiles) {
        if (classifyFileName(s) == LocalFileKind.image && File(s).existsSync()) {
          images.add(s);
        }
      }
    }
    if (!images.contains(filePath)) {
      images.insert(0, filePath);
    }
    final initialIndex = images.indexOf(filePath).clamp(0, images.length - 1);
    if (!context.mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ImageViewerPage(
          imagePaths: images,
          initialIndex: initialIndex,
        ),
      ),
    );
    return;
  }

  if (kind == LocalFileKind.text) {
    if (!context.mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => TextViewerPage(filePath: filePath),
      ),
    );
    return;
  }

  if (kind == LocalFileKind.video || kind == LocalFileKind.audio) {
    final isAudio = kind == LocalFileKind.audio;
    final candidates = siblingFiles ?? _discoverSiblingFiles(file.parent);
    final mediaItems = <MediaSourceItem>[];
    final externalSubs = <ExternalSubtitleOption>[];

    for (final s in candidates) {
      if (!File(s).existsSync()) continue;
      if (isSubtitleFileName(s)) {
        externalSubs.add(ExternalSubtitleOption(label: p.basename(s), uri: s));
        continue;
      }
      final sKind = classifyFileName(s);
      if ((isAudio && sKind == LocalFileKind.audio) ||
          (!isAudio && sKind == LocalFileKind.video)) {
        mediaItems.add(
          MediaSourceItem(
            title: p.basename(s),
            uri: s,
            isAudio: isAudio,
            isStreaming: false,
            localFilePath: s,
          ),
        );
      }
    }

    var initialIndex = mediaItems.indexWhere((m) => m.localFilePath == filePath);
    if (initialIndex < 0) {
      mediaItems.insert(
        0,
        MediaSourceItem(
          title: p.basename(filePath),
          uri: filePath,
          isAudio: isAudio,
          isStreaming: false,
          localFilePath: filePath,
        ),
      );
      initialIndex = 0;
    }

    if (!context.mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => MediaPlayerPage(
          items: mediaItems,
          initialIndex: initialIndex,
          externalSubtitles: externalSubs,
        ),
      ),
    );
    return;
  }

  try {
    await LocalOpener.openFileWithSystem(filePath);
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(e.toString()),
        backgroundColor: Theme.of(context).colorScheme.error,
      ),
    );
  }
}

/// Opens a live streaming media file from the local Rust HTTP Range endpoint ("边下边播").
Future<void> openStreamingMedia(
  BuildContext context, {
  required List<MediaSourceItem> items,
  required int initialIndex,
  List<ExternalSubtitleOption> externalSubtitles = const [],
}) async {
  if (items.isEmpty || !context.mounted) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => MediaPlayerPage(
        items: items,
        initialIndex: initialIndex,
        externalSubtitles: externalSubtitles,
      ),
    ),
  );
}

List<String> _discoverSiblingFiles(Directory dir) {
  try {
    final list = dir
        .listSync(followLinks: false)
        .whereType<File>()
        .map((f) => f.path)
        .toList();
    list.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return list;
  } catch (_) {
    return const [];
  }
}

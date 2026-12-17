import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

enum LocalFileKind {
  image,
  text,
  video,
  audio,
  archive,
  document,
  other,
}

String formatBytes(num bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  final decimals = unitIndex == 0 ? 0 : (value >= 100 ? 1 : 2);
  return '${value.toStringAsFixed(decimals)} ${units[unitIndex]}';
}

String formatSpeed(double bps) {
  if (bps <= 0) return '0 B/s';
  return '${formatBytes(bps)}/s';
}

String formatTimestamp(DateTime dt) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
}

String formatMediaDuration(Duration d) {
  if (d.isNegative) return '00:00';
  final totalSeconds = d.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${two(minutes)}:${two(seconds)}';
  }
  return '${two(minutes)}:${two(seconds)}';
}

String formatStateLabel(String state, bool finished) {
  if (finished) return '已完成';
  switch (state) {
    case 'initializing':
      return '初始化中';
    case 'live':
      return '下载中';
    case 'paused':
      return '已暂停';
    case 'error':
      return '出错';
    default:
      return state;
  }
}

LocalFileKind classifyFileName(String filename) {
  final lower = filename.toLowerCase();
  if (_hasAnySuffix(lower, ['.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp'])) {
    return LocalFileKind.image;
  }
  if (_hasAnySuffix(lower, [
    '.txt',
    '.md',
    '.markdown',
    '.json',
    '.srt',
    '.ass',
    '.vtt',
    '.nfo',
    '.log',
    '.csv',
    '.xml',
    '.yaml',
    '.yml',
    '.ini',
    '.conf',
    '.cfg',
    '.toml',
    '.html',
    '.htm',
    '.css',
    '.js',
    '.ts',
    '.dart',
    '.rs',
    '.py',
    '.sh',
    '.ps1',
    '.bat',
  ])) {
    return LocalFileKind.text;
  }
  if (_hasAnySuffix(lower, ['.mp4', '.mkv', '.mov', '.avi', '.webm', '.flv', '.m4v', '.ts', '.wmv'])) {
    return LocalFileKind.video;
  }
  if (_hasAnySuffix(lower, ['.mp3', '.flac', '.wav', '.aac', '.ogg', '.m4a', '.opus'])) {
    return LocalFileKind.audio;
  }
  if (_hasAnySuffix(lower, ['.zip', '.rar', '.7z', '.tar', '.gz', '.bz2', '.xz', '.iso'])) {
    return LocalFileKind.archive;
  }
  if (_hasAnySuffix(lower, ['.pdf', '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.epub'])) {
    return LocalFileKind.document;
  }
  return LocalFileKind.other;
}

bool canPreviewInApp(String filename) {
  final kind = classifyFileName(filename);
  return kind == LocalFileKind.image ||
      kind == LocalFileKind.text ||
      kind == LocalFileKind.video ||
      kind == LocalFileKind.audio;
}

bool isMediaFileName(String filename) {
  final kind = classifyFileName(filename);
  return kind == LocalFileKind.video || kind == LocalFileKind.audio;
}

bool isSubtitleFileName(String filename) {
  final lower = filename.toLowerCase();
  return _hasAnySuffix(lower, ['.srt', '.ass', '.ssa', '.vtt']);
}

String labelForFileKind(LocalFileKind kind) {
  return switch (kind) {
    LocalFileKind.image => '图片',
    LocalFileKind.text => '文本',
    LocalFileKind.video => '视频',
    LocalFileKind.audio => '音频',
    LocalFileKind.archive => '压缩包',
    LocalFileKind.document => '文档',
    LocalFileKind.other => '文件',
  };
}

IconData iconForFileName(String filename) {
  return switch (classifyFileName(filename)) {
    LocalFileKind.video => Icons.movie_outlined,
    LocalFileKind.audio => Icons.music_note_outlined,
    LocalFileKind.image => Icons.image_outlined,
    LocalFileKind.text => Icons.description_outlined,
    LocalFileKind.archive => Icons.folder_zip_outlined,
    LocalFileKind.document => Icons.article_outlined,
    LocalFileKind.other => Icons.insert_drive_file_outlined,
  };
}

/// Resolves a torrent's relative file path against its output folder safely on both Windows and Android.
String resolveLocalTorrentFilePath(String outputFolder, String relativePath) {
  final segments = relativePath
      .split(RegExp(r'[/\\]+'))
      .where((s) => s.isNotEmpty && s != '.' && s != '..')
      .toList();
  if (segments.isEmpty) return outputFolder;
  final direct = p.joinAll([outputFolder, ...segments]);
  if (File(direct).existsSync()) return direct;

  // Fallback for single-file torrents where outputFolder may already be the parent directory
  final leaf = p.join(outputFolder, segments.last);
  if (File(leaf).existsSync()) return leaf;
  return direct;
}

bool _hasAnySuffix(String input, List<String> suffixes) {
  for (final s in suffixes) {
    if (input.endsWith(s)) return true;
  }
  return false;
}

import 'dart:io';

enum LocalFileSortMode { name, modifiedDesc, sizeDesc }

class LocalFsEntry {
  final FileSystemEntity entity;
  final String name;
  final bool isDir;
  final int sizeBytes;
  final int childCount;
  final DateTime modified;

  const LocalFsEntry({
    required this.entity,
    required this.name,
    required this.isDir,
    required this.sizeBytes,
    required this.childCount,
    required this.modified,
  });
}

void sortLocalFsEntries(List<LocalFsEntry> list, LocalFileSortMode sortMode) {
  list.sort((a, b) {
    if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
    return switch (sortMode) {
      LocalFileSortMode.name => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      LocalFileSortMode.modifiedDesc => b.modified.compareTo(a.modified),
      LocalFileSortMode.sizeDesc => b.sizeBytes.compareTo(a.sizeBytes),
    };
  });
}

Future<(int, int)> summarizeLocalFolder(Directory dir) async {
  var count = 0;
  var totalBytes = 0;
  try {
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        count++;
        try {
          totalBytes += await entity.length();
        } catch (_) {}
      }
      if (count >= 500) break;
    }
  } catch (_) {}
  return (count, totalBytes);
}

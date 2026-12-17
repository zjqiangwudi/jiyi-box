import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/engine/nas_api.dart';
import '../../core/models/nas_models.dart';
import '../../core/utils/formatters.dart';

class NasUploadItem {
  final File file;
  final String targetDir;

  const NasUploadItem({
    required this.file,
    required this.targetDir,
  });
}

class NasUploadResult {
  final int succeeded;
  final int failed;
  final bool cancelled;
  final String? lastError;
  final List<String> uploadedRelPaths;

  const NasUploadResult({
    required this.succeeded,
    required this.failed,
    required this.cancelled,
    this.lastError,
    this.uploadedRelPaths = const [],
  });
}

class NasDownloadResult {
  final String? savedPath;
  final bool cancelled;
  final String? error;

  const NasDownloadResult({
    this.savedPath,
    required this.cancelled,
    this.error,
  });
}

String _joinNasDir(String base, String sub) {
  final cleanBase = base.trim().replaceAll('\\', '/').replaceAll(RegExp(r'^/+|/+$'), '');
  final cleanSub = sub.trim().replaceAll('\\', '/').replaceAll(RegExp(r'^/+|/+$'), '');
  if (cleanBase.isEmpty) return cleanSub.isEmpty ? 'private' : cleanSub;
  if (cleanSub.isEmpty) return cleanBase;
  return '$cleanBase/$cleanSub';
}

/// Expands a mix of local files and directories into flat upload items while preserving folder structure.
Future<List<NasUploadItem>> expandLocalPathsForUpload(
  List<String> localPaths, {
  String baseTargetDir = 'private',
}) async {
  final rootTarget =
      baseTargetDir.trim().isEmpty ? 'private' : baseTargetDir.trim();
  final items = <NasUploadItem>[];

  for (final rawPath in localPaths) {
    final type = FileSystemEntity.typeSync(rawPath, followLinks: false);
    if (type == FileSystemEntityType.file) {
      items.add(NasUploadItem(file: File(rawPath), targetDir: rootTarget));
    } else if (type == FileSystemEntityType.directory) {
      final dir = Directory(rawPath);
      final folderName = p.basename(dir.path);
      final folderTarget = _joinNasDir(rootTarget, folderName);
      try {
        await for (final entity in dir.list(recursive: true, followLinks: false)) {
          if (entity is File) {
            final name = p.basename(entity.path);
            if (name.startsWith('.')) continue;
            final relParent = p.relative(entity.parent.path, from: dir.path);
            final subDir = (relParent == '.' || relParent.isEmpty)
                ? folderTarget
                : _joinNasDir(folderTarget, relParent);
            items.add(NasUploadItem(file: entity, targetDir: subDir));
          }
        }
      } catch (_) {}
    }
  }
  return items;
}

/// Displays a modal progress dialog uploading one or more local files/folders to NAS.
Future<NasUploadResult?> showNasUploadDialog(
  BuildContext context, {
  required NasApiClient api,
  required List<String> localPaths,
  String targetDir = 'private',
  bool cleanupLocalFilesAfter = false,
}) async {
  final items = await expandLocalPathsForUpload(
    localPaths,
    baseTargetDir: targetDir,
  );
  if (!context.mounted) return null;
  if (items.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('没有找到可上传的本地文件')),
    );
    return null;
  }

  return showDialog<NasUploadResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _NasUploadProgressDialog(
      api: api,
      items: items,
      cleanupLocalFilesAfter: cleanupLocalFilesAfter,
    ),
  );
}

/// Displays a modal progress dialog downloading a single NAS file into local storage.
Future<NasDownloadResult?> showNasDownloadDialog(
  BuildContext context, {
  required NasApiClient api,
  required NasEntry entry,
  required String localDownloadRoot,
}) async {
  final saveDir = Directory(p.join(localDownloadRoot, 'NAS下载'));
  await saveDir.create(recursive: true);
  final savePath = _uniqueLocalFilePath(saveDir.path, entry.name);
  if (!context.mounted) return null;

  return showDialog<NasDownloadResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _NasDownloadProgressDialog(
      api: api,
      entry: entry,
      savePath: savePath,
    ),
  );
}

String _uniqueLocalFilePath(String dirPath, String filename) {
  var candidate = p.join(dirPath, filename);
  if (!File(candidate).existsSync()) return candidate;
  final ext = p.extension(filename);
  final stem = p.basenameWithoutExtension(filename);
  for (var i = 1; i < 1000; i++) {
    candidate = p.join(dirPath, '$stem ($i)$ext');
    if (!File(candidate).existsSync()) return candidate;
  }
  return p.join(dirPath, '${DateTime.now().millisecondsSinceEpoch}_$filename');
}

class _NasUploadProgressDialog extends StatefulWidget {
  const _NasUploadProgressDialog({
    required this.api,
    required this.items,
    required this.cleanupLocalFilesAfter,
  });

  final NasApiClient api;
  final List<NasUploadItem> items;
  final bool cleanupLocalFilesAfter;

  @override
  State<_NasUploadProgressDialog> createState() => _NasUploadProgressDialogState();
}

class _NasUploadProgressDialogState extends State<_NasUploadProgressDialog> {
  final CancelToken _cancelToken = CancelToken();

  int _currentIndex = 0;
  int _sentBytes = 0;
  int _totalBytes = 0;
  int _succeeded = 0;
  int _failed = 0;
  bool _cancelling = false;
  String? _lastError;
  final List<String> _uploadedRelPaths = <String>[];

  @override
  void initState() {
    super.initState();
    _runUpload();
  }

  Future<void> _runUpload() async {
    try {
      for (var i = 0; i < widget.items.length; i++) {
        if (_cancelToken.isCancelled) break;
        final item = widget.items[i];
        final len = await item.file.length();
        if (!mounted) return;
        setState(() {
          _currentIndex = i;
          _sentBytes = 0;
          _totalBytes = len;
        });

        try {
          final uploadedRel = await widget.api.uploadFileChunked(
            item.file,
            targetDir: item.targetDir,
            cancelToken: _cancelToken,
            onProgress: (sent, total) {
              if (!mounted) return;
              setState(() {
                _sentBytes = sent;
                _totalBytes = total;
              });
            },
          );
          _uploadedRelPaths.add(uploadedRel);
          _succeeded++;
        } catch (e) {
          if (_cancelToken.isCancelled) break;
          _failed++;
          _lastError = e.toString();
        }
      }
    } finally {
      if (widget.cleanupLocalFilesAfter) {
        for (final item in widget.items) {
          try {
            if (await item.file.exists()) {
              await item.file.delete();
            }
          } catch (_) {}
        }
      }
      if (mounted) {
        Navigator.of(context).pop(
          NasUploadResult(
            succeeded: _succeeded,
            failed: _failed,
            cancelled: _cancelToken.isCancelled,
            lastError: _lastError,
            uploadedRelPaths: List.unmodifiable(_uploadedRelPaths),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalCount = widget.items.length;
    final current = widget.items[_currentIndex.clamp(0, totalCount - 1)];
    final fileName = p.basename(current.file.path);
    final progress = _totalBytes > 0
        ? (_sentBytes / _totalBytes).clamp(0.0, 1.0)
        : 0.0;

    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(Icons.cloud_upload_outlined, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                totalCount > 1
                    ? '上传到 NAS（${_currentIndex + 1}/$totalCount）'
                    : '上传到 NAS',
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                fileName,
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                '目标目录：${current.targetDir}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 14),
              LinearProgressIndicator(
                value: _totalBytes > 0 ? progress : null,
                minHeight: 7,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${formatBytes(_sentBytes)} / ${formatBytes(_totalBytes)}',
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    '${(progress * 100).toStringAsFixed(1)}%',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ),
              if (_failed > 0) ...[
                const SizedBox(height: 8),
                Text(
                  '已有 $_failed 个文件上传失败',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _cancelling
                ? null
                : () {
                    setState(() => _cancelling = true);
                    _cancelToken.cancel('用户取消上传');
                  },
            child: Text(_cancelling ? '正在取消…' : '取消上传'),
          ),
        ],
      ),
    );
  }
}

class _NasDownloadProgressDialog extends StatefulWidget {
  const _NasDownloadProgressDialog({
    required this.api,
    required this.entry,
    required this.savePath,
  });

  final NasApiClient api;
  final NasEntry entry;
  final String savePath;

  @override
  State<_NasDownloadProgressDialog> createState() => _NasDownloadProgressDialogState();
}

class _NasDownloadProgressDialogState extends State<_NasDownloadProgressDialog> {
  final CancelToken _cancelToken = CancelToken();

  int _received = 0;
  int _total = 0;
  bool _cancelling = false;

  @override
  void initState() {
    super.initState();
    _total = widget.entry.sizeBytes;
    _runDownload();
  }

  Future<void> _runDownload() async {
    try {
      await widget.api.downloadFileToLocal(
        widget.entry.relPath,
        widget.savePath,
        cancelToken: _cancelToken,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _received = received;
            if (total > 0) _total = total;
          });
        },
      );
      if (mounted) {
        Navigator.of(context).pop(
          NasDownloadResult(
            savedPath: widget.savePath,
            cancelled: false,
          ),
        );
      }
    } catch (e) {
      // Remove incomplete local file on failure or cancellation
      try {
        final f = File(widget.savePath);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
      if (mounted) {
        Navigator.of(context).pop(
          NasDownloadResult(
            cancelled: _cancelToken.isCancelled,
            error: _cancelToken.isCancelled ? null : e.toString(),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : 0.0;

    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(Icons.cloud_download_outlined, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '从 NAS 下载到本地',
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.entry.name,
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                '保存到：${widget.savePath}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 14),
              LinearProgressIndicator(
                value: _total > 0 ? progress : null,
                minHeight: 7,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${formatBytes(_received)} / ${formatBytes(_total)}',
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    '${(progress * 100).toStringAsFixed(1)}%',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _cancelling
                ? null
                : () {
                    setState(() => _cancelling = true);
                    _cancelToken.cancel('用户取消下载');
                  },
            child: Text(_cancelling ? '正在取消…' : '取消下载'),
          ),
        ],
      ),
    );
  }
}

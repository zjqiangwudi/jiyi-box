import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/utils/formatters.dart';
import '../../core/utils/local_opener.dart';

class ImageViewerPage extends StatefulWidget {
  const ImageViewerPage({
    super.key,
    required this.imagePaths,
    required this.initialIndex,
    this.titles,
  });

  /// Supports both local file paths and `http://` / `https://` NAS stream URLs.
  final List<String> imagePaths;
  final int initialIndex;
  final List<String>? titles;

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> {
  late PageController _pageController;
  late int _currentIndex;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex.clamp(0, widget.imagePaths.length - 1);
    _pageController = PageController(initialPage: _currentIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  String get _currentSource => widget.imagePaths[_currentIndex];

  bool _isRemote(String src) =>
      src.startsWith('http://') || src.startsWith('https://');

  String _titleFor(int index) {
    final custom = widget.titles;
    if (custom != null && index < custom.length && custom[index].isNotEmpty) {
      return custom[index];
    }
    final src = widget.imagePaths[index];
    if (_isRemote(src)) {
      final parsed = Uri.tryParse(src);
      final qPath = parsed?.queryParameters['path'];
      if (qPath != null && qPath.isNotEmpty) return p.basename(qPath);
      return p.basename(parsed?.path ?? src);
    }
    return p.basename(src);
  }

  Future<void> _openWithSystem() async {
    if (_isRemote(_currentSource)) return;
    try {
      await LocalOpener.openFileWithSystem(_currentSource);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _revealOrShare() async {
    if (_isRemote(_currentSource)) return;
    try {
      if (Platform.isWindows) {
        await LocalOpener.revealFileInOs(_currentSource);
      } else if (Platform.isAndroid) {
        await LocalOpener.shareFileOnAndroid(_currentSource);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isRemote = _isRemote(_currentSource);
    final fileName = _titleFor(_currentIndex);
    final sizeText = (!isRemote && File(_currentSource).existsSync())
        ? formatBytes(File(_currentSource).lengthSync())
        : (isRemote ? 'NAS 在线预览' : '');

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black.withValues(alpha: 0.72),
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            Text(
              '${_currentIndex + 1} / ${widget.imagePaths.length}${sizeText.isNotEmpty ? ' · $sizeText' : ''}',
              style: TextStyle(fontSize: 12, color: Colors.white.withValues(alpha: 0.72)),
            ),
          ],
        ),
        actions: [
          if (!isRemote)
            IconButton(
              tooltip: '用系统程序打开',
              onPressed: _openWithSystem,
              icon: const Icon(Icons.open_in_new_rounded),
            ),
          if (!isRemote && (Platform.isWindows || Platform.isAndroid))
            IconButton(
              tooltip: Platform.isWindows ? '在资源管理器中定位' : '发送到其他应用',
              onPressed: _revealOrShare,
              icon: Icon(
                Platform.isWindows ? Icons.folder_open_outlined : Icons.share_outlined,
              ),
            ),
        ],
      ),
      body: PageView.builder(
        controller: _pageController,
        itemCount: widget.imagePaths.length,
        onPageChanged: (index) => setState(() => _currentIndex = index),
        itemBuilder: (context, index) {
          final src = widget.imagePaths[index];
          final remote = _isRemote(src);
          return Center(
            child: InteractiveViewer(
              minScale: 0.8,
              maxScale: 5.0,
              child: remote
                  ? Image.network(
                      src,
                      fit: BoxFit.contain,
                      loadingBuilder: (context, child, progress) {
                        if (progress == null) return child;
                        return const CircularProgressIndicator(color: Colors.white);
                      },
                      errorBuilder: (context, error, _) => _errorPlaceholder(error),
                    )
                  : Image.file(
                      File(src),
                      fit: BoxFit.contain,
                      errorBuilder: (context, error, _) => _errorPlaceholder(error),
                    ),
            ),
          );
        },
      ),
    );
  }

  Widget _errorPlaceholder(Object error) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.broken_image_outlined, color: Colors.white54, size: 48),
          const SizedBox(height: 12),
          Text(
            '无法预览此图片：$error',
            style: const TextStyle(color: Colors.white70),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/models/nas_models.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/local_opener.dart';

typedef RemoteTextLoader = Future<NasTextChunk> Function(int offset, int limit);

class TextViewerPage extends StatefulWidget {
  const TextViewerPage({
    super.key,
    this.filePath,
    this.remoteLoader,
    this.displayTitle,
  }) : assert(filePath != null || remoteLoader != null);

  final String? filePath;
  final RemoteTextLoader? remoteLoader;
  final String? displayTitle;

  @override
  State<TextViewerPage> createState() => _TextViewerPageState();
}

class _TextViewerPageState extends State<TextViewerPage> {
  static const int _chunkBytes = 512 * 1024;

  String _content = '';
  int _loadedBytes = 0;
  int _totalBytes = 0;
  String _encodingLabel = 'UTF-8';
  bool _loading = true;
  bool _monospace = true;
  double _fontSize = 14;
  String? _error;

  bool get _isRemote => widget.remoteLoader != null;

  @override
  void initState() {
    super.initState();
    _loadChunk(reset: true);
  }

  Future<void> _loadChunk({required bool reset}) async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final start = reset ? 0 : _loadedBytes;
      if (_isRemote) {
        final chunk = await widget.remoteLoader!(start, _chunkBytes);
        if (!mounted) return;
        setState(() {
          _totalBytes = chunk.totalBytes;
          _loadedBytes = chunk.loadedBytes;
          _encodingLabel = 'NAS · UTF-8';
          _content = reset ? chunk.content : '$_content${chunk.content}';
          _loading = false;
        });
        return;
      }

      final file = File(widget.filePath!);
      if (!await file.exists()) {
        throw const FileSystemException('文件不存在');
      }
      final stat = await file.stat();
      final total = stat.size;
      final end = (start + _chunkBytes).clamp(0, total);

      final raf = await file.open();
      List<int> bytes;
      try {
        await raf.setPosition(start);
        bytes = await raf.read(end - start);
      } finally {
        await raf.close();
      }

      if (start == 0 &&
          bytes.length >= 3 &&
          bytes[0] == 0xEF &&
          bytes[1] == 0xBB &&
          bytes[2] == 0xBF) {
        bytes = bytes.sublist(3);
      }

      String decoded;
      String enc;
      try {
        decoded = utf8.decode(bytes);
        enc = 'UTF-8';
      } on FormatException {
        decoded = utf8.decode(bytes, allowMalformed: true);
        enc = 'UTF-8 (容错)';
      }

      if (!mounted) return;
      setState(() {
        _totalBytes = total;
        _loadedBytes = end;
        _encodingLabel = enc;
        _content = reset ? decoded : '$_content$decoded';
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '读取文本失败：$e';
        _loading = false;
      });
    }
  }

  Future<void> _openWithSystem() async {
    if (_isRemote || widget.filePath == null) return;
    try {
      await LocalOpener.openFileWithSystem(widget.filePath!);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _revealOrShare() async {
    if (_isRemote || widget.filePath == null) return;
    try {
      if (Platform.isWindows) {
        await LocalOpener.revealFileInOs(widget.filePath!);
      } else if (Platform.isAndroid) {
        await LocalOpener.shareFileOnAndroid(widget.filePath!);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileName = widget.displayTitle ??
        (widget.filePath != null ? p.basename(widget.filePath!) : '文本预览');
    final hasMore = _loadedBytes < _totalBytes;

    return Scaffold(
      appBar: AppBar(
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
              '${formatBytes(_totalBytes)} · $_encodingLabel${hasMore ? '（已加载 ${formatBytes(_loadedBytes)}）' : ''}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: _monospace ? '切换普通字体' : '切换等宽字体',
            onPressed: () => setState(() => _monospace = !_monospace),
            icon: Icon(_monospace ? Icons.code_rounded : Icons.text_fields_rounded),
          ),
          IconButton(
            tooltip: '复制已加载内容',
            onPressed: _content.isEmpty
                ? null
                : () {
                    Clipboard.setData(ClipboardData(text: _content));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已复制文本内容')),
                    );
                  },
            icon: const Icon(Icons.copy_outlined),
          ),
          if (!_isRemote)
            IconButton(
              tooltip: '用系统程序打开',
              onPressed: _openWithSystem,
              icon: const Icon(Icons.open_in_new_rounded),
            ),
          if (!_isRemote && (Platform.isWindows || Platform.isAndroid))
            IconButton(
              tooltip: Platform.isWindows ? '在资源管理器中定位' : '发送到其他应用',
              onPressed: _revealOrShare,
              icon: Icon(
                Platform.isWindows ? Icons.folder_open_outlined : Icons.share_outlined,
              ),
            ),
        ],
      ),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ),
            )
          : _loading && _content.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                      color: theme.colorScheme.surfaceContainerLowest,
                      child: Row(
                        children: [
                          Text('字号 ${_fontSize.toInt()}', style: theme.textTheme.labelSmall),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: _fontSize > 11
                                ? () => setState(() => _fontSize -= 1)
                                : null,
                            icon: const Icon(Icons.remove, size: 16),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: _fontSize < 24
                                ? () => setState(() => _fontSize += 1)
                                : null,
                            icon: const Icon(Icons.add, size: 16),
                          ),
                          const Spacer(),
                          if (hasMore)
                            TextButton.icon(
                              onPressed: _loading ? null : () => _loadChunk(reset: false),
                              icon: const Icon(Icons.expand_more_rounded, size: 18),
                              label: const Text('继续加载 512 KB'),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: Scrollbar(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: SizedBox(
                            width: double.infinity,
                            child: SelectableText(
                              _content.isEmpty ? '（空文件）' : _content,
                              style: TextStyle(
                                fontSize: _fontSize,
                                height: 1.55,
                                fontFamily: _monospace ? 'monospace' : null,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}

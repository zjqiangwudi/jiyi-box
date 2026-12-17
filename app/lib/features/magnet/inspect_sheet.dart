import 'dart:io';

import 'package:file_selector_windows/file_selector_windows.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models/torrent_models.dart';
import '../../core/utils/formatters.dart';

class InspectSelectionResult {
  final List<int> selectedFileIds;
  final String outputFolder;

  const InspectSelectionResult({
    required this.selectedFileIds,
    required this.outputFolder,
  });
}

class InspectMagnetSheet extends StatefulWidget {
  const InspectMagnetSheet({
    super.key,
    required this.result,
    required this.initialOutputFolder,
    this.isNasMode = false,
  });

  final MagnetInspectResult result;
  final String initialOutputFolder;
  final bool isNasMode;

  @override
  State<InspectMagnetSheet> createState() => _InspectMagnetSheetState();
}

class _InspectMagnetSheetState extends State<InspectMagnetSheet> {
  late Set<int> _selectedIds;
  late String _outputFolder;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _selectedIds = widget.result.files.map((f) => f.id).toSet();
    _outputFolder = widget.initialOutputFolder;
  }

  int get _selectedTotalBytes {
    var sum = 0;
    for (final f in widget.result.files) {
      if (_selectedIds.contains(f.id)) {
        sum += f.length;
      }
    }
    return sum;
  }

  List<TorrentFileInfo> get _filteredFiles {
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return widget.result.files;
    return widget.result.files
        .where((f) => f.path.toLowerCase().contains(q) || f.name.toLowerCase().contains(q))
        .toList();
  }

  Future<void> _pickFolder() async {
    if (!Platform.isWindows) return;
    final selected = await FileSelectorWindows().getDirectoryPath(
      initialDirectory: _outputFolder,
      confirmButtonText: '选择此目录',
    );
    if (selected != null && selected.trim().isNotEmpty) {
      setState(() => _outputFolder = selected.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final files = _filteredFiles;
    final allSelected = _selectedIds.length == widget.result.files.length;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 16,
          bottom: 16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.result.name,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            '共 ${widget.result.files.length} 个文件 · ${formatBytes(widget.result.totalBytes)}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (widget.result.infoHash.isNotEmpty)
                            InkWell(
                              onTap: () {
                                Clipboard.setData(
                                  ClipboardData(text: widget.result.infoHash),
                                );
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('已复制 InfoHash')),
                                );
                              },
                              child: Text(
                                'Hash: ${widget.result.infoHash.substring(0, widget.result.infoHash.length.clamp(0, 12))}…',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              child: Row(
                children: [
                  Icon(
                    widget.isNasMode ? Icons.dns_outlined : Icons.folder_outlined,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.isNasMode
                          ? '将由 NAS 服务端离线下载至 downloads/ 目录'
                          : _outputFolder,
                      style: theme.textTheme.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (!widget.isNasMode && Platform.isWindows)
                    TextButton(
                      onPressed: _pickFolder,
                      child: const Text('更改目录'),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      if (allSelected) {
                        _selectedIds.clear();
                      } else {
                        _selectedIds = widget.result.files.map((f) => f.id).toSet();
                      }
                    });
                  },
                  icon: Icon(
                    allSelected ? Icons.deselect_outlined : Icons.select_all_outlined,
                    size: 18,
                  ),
                  label: Text(allSelected ? '取消全选' : '全选'),
                ),
                const Spacer(),
                if (widget.result.files.length > 6)
                  SizedBox(
                    width: 180,
                    height: 36,
                    child: TextField(
                      onChanged: (v) => setState(() => _searchQuery = v),
                      decoration: const InputDecoration(
                        hintText: '筛选文件名...',
                        prefixIcon: Icon(Icons.search, size: 18),
                        contentPadding: EdgeInsets.symmetric(vertical: 0, horizontal: 8),
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
              ],
            ),
            const Divider(height: 1),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: files.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final file = files[index];
                    final checked = _selectedIds.contains(file.id);
                    return CheckboxListTile(
                      value: checked,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      secondary: Icon(
                        iconForFileName(file.name),
                        color: theme.colorScheme.primary,
                      ),
                      title: Text(
                        file.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${file.path != file.name ? '${file.path} · ' : ''}${formatBytes(file.length)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onChanged: (val) {
                        setState(() {
                          if (val == true) {
                            _selectedIds.add(file.id);
                          } else {
                            _selectedIds.remove(file.id);
                          }
                        });
                      },
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _selectedIds.isEmpty
                  ? null
                  : () {
                      final sortedIds = _selectedIds.toList()..sort();
                      Navigator.of(context).pop(
                        InspectSelectionResult(
                          selectedFileIds: sortedIds,
                          outputFolder: _outputFolder,
                        ),
                      );
                    },
              icon: Icon(
                widget.isNasMode
                    ? Icons.cloud_download_outlined
                    : Icons.download_rounded,
              ),
              label: Text(
                widget.isNasMode
                    ? '提交 NAS 离线下载（${_selectedIds.length} 个文件 · ${formatBytes(_selectedTotalBytes)}）'
                    : '下载已选（${_selectedIds.length} 个文件 · ${formatBytes(_selectedTotalBytes)}）',
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

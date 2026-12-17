import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

typedef _ShellExecuteWNative = ffi.IntPtr Function(
  ffi.IntPtr hwnd,
  ffi.Pointer<Utf16> lpOperation,
  ffi.Pointer<Utf16> lpFile,
  ffi.Pointer<Utf16> lpParameters,
  ffi.Pointer<Utf16> lpDirectory,
  ffi.Int32 nShowCmd,
);
typedef _ShellExecuteWDart = int Function(
  int hwnd,
  ffi.Pointer<Utf16> lpOperation,
  ffi.Pointer<Utf16> lpFile,
  ffi.Pointer<Utf16> lpParameters,
  ffi.Pointer<Utf16> lpDirectory,
  int nShowCmd,
);

class LocalOpenerException implements Exception {
  final String message;
  const LocalOpenerException(this.message);

  @override
  String toString() => message;
}

class LocalOpener {
  static const MethodChannel _channel = MethodChannel('io.jiyibox.jiyi_box/local_opener');
  static _ShellExecuteWDart? _shellExecuteW;

  static _ShellExecuteWDart _resolveShellExecuteW() {
    if (_shellExecuteW != null) return _shellExecuteW!;
    final shell32 = ffi.DynamicLibrary.open('shell32.dll');
    _shellExecuteW =
        shell32.lookupFunction<_ShellExecuteWNative, _ShellExecuteWDart>('ShellExecuteW');
    return _shellExecuteW!;
  }

  /// Opens a folder in Windows Explorer. On Android, returns false (use built-in folder browser).
  static Future<bool> openFolderInOs(String folderPath) async {
    if (!Platform.isWindows) return false;
    final dir = Directory(folderPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    await Process.start('explorer.exe', [dir.path]);
    return true;
  }

  /// Highlights a specific file inside Windows Explorer (`/select,<path>`).
  static Future<bool> revealFileInOs(String filePath) async {
    if (!Platform.isWindows) return false;
    final file = File(filePath);
    if (!await file.exists()) {
      throw LocalOpenerException('文件不存在：$filePath');
    }
    await Process.start('explorer.exe', ['/select,${file.path}']);
    return true;
  }

  /// Opens a local file using the OS default application (Windows `ShellExecuteW` / Android `ACTION_VIEW`).
  static Future<void> openFileWithSystem(String filePath, {String? mimeType}) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw LocalOpenerException('本地文件尚未落盘或不存在：$filePath');
    }

    if (Platform.isWindows) {
      final exec = _resolveShellExecuteW();
      final opPtr = 'open'.toNativeUtf16();
      final filePtr = file.path.toNativeUtf16();
      final dirPtr = file.parent.path.toNativeUtf16();
      try {
        // SW_SHOWNORMAL = 1; ShellExecuteW returns > 32 on success.
        final res = exec(0, opPtr, filePtr, ffi.nullptr, dirPtr, 1);
        if (res <= 32) {
          throw LocalOpenerException('调用系统默认程序打开失败（错误码 $res），请确认系统已关联该文件类型');
        }
      } finally {
        calloc.free(opPtr);
        calloc.free(filePtr);
        calloc.free(dirPtr);
      }
      return;
    }

    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<bool>('openFile', {
          'path': file.path,
          'mimeType': mimeType,
        });
        return;
      } on PlatformException catch (e) {
        throw LocalOpenerException(e.message ?? '调用系统应用打开失败');
      }
    }

    throw const LocalOpenerException('当前平台暂不支持外部打开');
  }

  /// Sends/shares a local file via Android system share sheet.
  static Future<void> shareFileOnAndroid(String filePath, {String? mimeType}) async {
    if (!Platform.isAndroid) return;
    final file = File(filePath);
    if (!await file.exists()) {
      throw LocalOpenerException('文件不存在：$filePath');
    }
    try {
      await _channel.invokeMethod<bool>('shareFile', {
        'path': file.path,
        'mimeType': mimeType,
      });
    } on PlatformException catch (e) {
      throw LocalOpenerException(e.message ?? '调用系统分享失败');
    }
  }

  /// Opens Android's native system file picker (returns staged temporary file paths).
  /// Set [mediaOnly] to true to filter directly to photos and videos.
  static Future<List<String>> pickFilesOnAndroid({bool mediaOnly = false}) async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('pickFiles', {
        'mediaOnly': mediaOnly,
      });
      if (raw == null) return const [];
      return raw.whereType<String>().toList();
    } on PlatformException catch (e) {
      throw LocalOpenerException(e.message ?? '打开文件选择器失败');
    }
  }
}

import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

typedef _EngineStartNative = ffi.Int32 Function(
  ffi.Pointer<Utf8> downloadDir,
  ffi.Pointer<Utf8> persistenceDir,
);
typedef _EngineStartDart = int Function(
  ffi.Pointer<Utf8> downloadDir,
  ffi.Pointer<Utf8> persistenceDir,
);

typedef _EnginePortNative = ffi.Int32 Function();
typedef _EnginePortDart = int Function();

typedef _EngineStopNative = ffi.Void Function();
typedef _EngineStopDart = void Function();

typedef _LastErrorNative = ffi.Pointer<Utf8> Function();
typedef _LastErrorDart = ffi.Pointer<Utf8> Function();

typedef _FreeStringNative = ffi.Void Function(ffi.Pointer<Utf8> ptr);
typedef _FreeStringDart = void Function(ffi.Pointer<Utf8> ptr);

class NativeEngineException implements Exception {
  final String message;
  const NativeEngineException(this.message);

  @override
  String toString() => message;
}

class NativeEngineBridge {
  NativeEngineBridge._(ffi.DynamicLibrary lib)
      : _start = lib.lookupFunction<_EngineStartNative, _EngineStartDart>('jiyi_engine_start'),
        _port = lib.lookupFunction<_EnginePortNative, _EnginePortDart>('jiyi_engine_port'),
        _stop = lib.lookupFunction<_EngineStopNative, _EngineStopDart>('jiyi_engine_stop'),
        _lastError = lib.lookupFunction<_LastErrorNative, _LastErrorDart>('jiyi_last_error'),
        _freeString = lib.lookupFunction<_FreeStringNative, _FreeStringDart>('jiyi_free_string');

  final _EngineStartDart _start;
  final _EnginePortDart _port;
  final _EngineStopDart _stop;
  final _LastErrorDart _lastError;
  final _FreeStringDart _freeString;

  static NativeEngineBridge? _instance;

  static NativeEngineBridge get instance {
    return _instance ??= NativeEngineBridge._(_openLibrary());
  }

  static ffi.DynamicLibrary _openLibrary() {
    if (Platform.isAndroid) {
      return ffi.DynamicLibrary.open('libjiyi_box_ffi.so');
    }
    if (Platform.isWindows) {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final candidates = <String>[
        p.join(exeDir, 'jiyi_box_ffi.dll'),
        'jiyi_box_ffi.dll',
      ];
      Object? lastErr;
      for (final candidate in candidates) {
        try {
          return ffi.DynamicLibrary.open(candidate);
        } catch (e) {
          lastErr = e;
        }
      }
      throw NativeEngineException(
        '无法加载原生引擎 jiyi_box_ffi.dll（请先运行 scripts/build_rust_windows.ps1）。详情：$lastErr',
      );
    }
    throw NativeEngineException('当前阶段仅支持 Windows 和 Android 平台。');
  }

  int start({
    required String downloadDir,
    required String persistenceDir,
  }) {
    final downloadPtr = downloadDir.toNativeUtf8();
    final persistPtr = persistenceDir.toNativeUtf8();
    try {
      final port = _start(downloadPtr, persistPtr);
      if (port <= 0) {
        final err = takeLastError() ?? '启动本地 Rust 磁力引擎失败（错误码：$port）';
        throw NativeEngineException(err);
      }
      return port;
    } finally {
      calloc.free(downloadPtr);
      calloc.free(persistPtr);
    }
  }

  int currentPort() => _port();

  void stop() => _stop();

  String? takeLastError() {
    final ptr = _lastError();
    if (ptr == ffi.nullptr) return null;
    try {
      return ptr.toDartString();
    } finally {
      _freeString(ptr);
    }
  }
}

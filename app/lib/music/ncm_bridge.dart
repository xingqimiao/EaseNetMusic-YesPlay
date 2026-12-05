import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'source.dart';

typedef _InitNative = Int32 Function(Pointer<Utf8>);
typedef _InitDart = int Function(Pointer<Utf8>);

typedef _CallNative = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _CallDart = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);

typedef _PollNative = Pointer<Utf8> Function();
typedef _PollDart = Pointer<Utf8> Function();

typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

/// Native Rust FFI bridge to `ncm_ffi.dll` (YetEaseMusic `ncm-api` + Listen Together).
class NcmBridge {
  NcmBridge._();

  static String? _dllPath;
  static bool _initialized = false;
  static _PollDart? _pollFn;
  static _FreeDart? _freeFn;

  static String _resolveDllPath() {
    if (_dllPath != null) return _dllPath!;
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = [
      p.join(exeDir, 'ncm_ffi.dll'),
      p.join(Directory.current.path, 'target', 'release', 'ncm_ffi.dll'),
      p.join(Directory.current.path, '..', 'target', 'release', 'ncm_ffi.dll'),
      p.join(Directory.current.path, 'target', 'debug', 'ncm_ffi.dll'),
      p.join(Directory.current.path, '..', 'target', 'debug', 'ncm_ffi.dll'),
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) {
        return _dllPath = p.normalize(c);
      }
    }
    return _dllPath = 'ncm_ffi.dll';
  }

  static void ensureInit(String supportDir) {
    if (_initialized) return;
    final path = _resolveDllPath();
    final lib = DynamicLibrary.open(path);
    final initFn = lib.lookupFunction<_InitNative, _InitDart>('ncm_init');
    _pollFn = lib.lookupFunction<_PollNative, _PollDart>('ncm_poll_event');
    _freeFn = lib.lookupFunction<_FreeNative, _FreeDart>('ncm_free_str');

    final dirPtr = supportDir.toNativeUtf8();
    try {
      final rc = initFn(dirPtr);
      if (rc != 0) {
        throw StateError('ncm_init failed with code $rc');
      }
      _initialized = true;
    } finally {
      calloc.free(dirPtr);
    }
  }

  /// Non-blocking poll for Listen Together / notice events emitted by the Rust background loop.
  static Map<String, dynamic>? pollEvent() {
    if (!_initialized) return null;
    final poll = _pollFn;
    final free = _freeFn;
    if (poll == null || free == null) return null;
    final ptr = poll();
    if (ptr == nullptr) return null;
    try {
      final raw = ptr.toDartString();
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    } finally {
      free(ptr);
    }
  }

  /// Runs a Rust bridge operation off the UI isolate and decodes its JSON response.
  static Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    final path = _resolveDllPath();
    final argsStr = jsonEncode(args);
    final raw = await Isolate.run(() {
      final lib = DynamicLibrary.open(path);
      final callFn = lib.lookupFunction<_CallNative, _CallDart>('ncm_call');
      final freeFn = lib.lookupFunction<_FreeNative, _FreeDart>('ncm_free_str');
      final opPtr = op.toNativeUtf8();
      final argsPtr = argsStr.toNativeUtf8();
      Pointer<Utf8> resPtr = nullptr;
      try {
        resPtr = callFn(opPtr, argsPtr);
        return resPtr.toDartString();
      } finally {
        calloc.free(opPtr);
        calloc.free(argsPtr);
        if (resPtr != nullptr) freeFn(resPtr);
      }
    });

    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    if (decoded['ok'] == true) {
      return decoded['data'];
    }
    final code = '${decoded['code'] ?? 'failed'}';
    final err = '${decoded['error'] ?? 'Unknown error'}';
    final kind = switch (code) {
      'signIn' => SourceErrorKind.signIn,
      'unavailable' => SourceErrorKind.unavailable,
      _ => SourceErrorKind.failed,
    };
    throw SourceError(kind, err);
  }
}

/// The few things the engine needs from a foundation library, with no
/// dependency on Flutter. A host can redirect [debugPrintSink],
/// [engineErrorReporter] and [hostPlatformResolver] to its own.
library;

import 'dart:async';

import 'host_platform_stub.dart'
    if (dart.library.io) 'host_platform_io.dart'
    if (dart.library.js_interop) 'host_platform_web.dart';
import 'isolate_compute_stub.dart'
    if (dart.library.io) 'isolate_compute_io.dart';

export 'package:meta/meta.dart'
    show
        immutable,
        internal,
        mustCallSuper,
        nonVirtual,
        optionalTypeArgs,
        protected,
        visibleForTesting;

/// Whether this is a release build.
const bool kReleaseMode = bool.fromEnvironment('dart.vm.product');

/// Whether this is a profile build.
const bool kProfileMode = bool.fromEnvironment('dart.vm.profile');

/// Whether this is a debug build.
const bool kDebugMode = !kReleaseMode && !kProfileMode;

/// Whether this build runs in a browser.
const bool kIsWeb = bool.fromEnvironment('dart.library.js_interop');

/// Whether this build was compiled to WebAssembly.
const bool kIsWasm = bool.fromEnvironment('dart.tool.dart2wasm');

/// A callback with no arguments and no result.
typedef VoidCallback = void Function();

/// Where [debugPrint] writes. Prints by default.
void Function(String? message) debugPrintSink = _print;

// ignore: avoid_print
void _print(String? message) => print(message);

/// Writes [message] to the debug log.
void debugPrint(String? message, {int? wrapWidth}) => debugPrintSink(message);

/// Receives an error the engine caught and carried on from.
typedef EngineErrorReporter =
    void Function(Object error, StackTrace? stack, String? context);

/// Where [reportEngineError] sends errors. Prints by default.
EngineErrorReporter engineErrorReporter = _printError;

void _printError(Object error, StackTrace? stack, String? context) {
  debugPrint(
    'flutter_scene caught an error${context == null ? '' : ' $context'}: '
    '$error',
  );
  if (stack != null) debugPrint(stack.toString());
}

/// Reports an error the engine caught and carried on from. [context] reads
/// after "the error was thrown", for example "while compiling a shader".
void reportEngineError(Object error, StackTrace? stack, {String? context}) =>
    engineErrorReporter(error, stack, context);

/// The operating system family the engine runs on. A browser reports the
/// system underneath it.
enum HostPlatform { android, fuchsia, iOS, linux, macOS, windows }

/// Reads the platform. A host that already knows it (and whose tests can
/// override it) installs its own.
HostPlatform Function() hostPlatformResolver = detectHostPlatform;

/// The platform the engine runs on.
HostPlatform get hostPlatform => hostPlatformResolver();

/// Runs [callback] on [message] off the calling isolate where the platform
/// has isolates, and after a turn of the event loop where it does not.
Future<R> compute<M, R>(
  FutureOr<R> Function(M message) callback,
  M message, {
  String? debugLabel,
}) => isolateCompute(callback, message, debugLabel: debugLabel);

/// [x] limited to the range from [min] to [max].
double clampDouble(double x, double min, double max) {
  if (x < min) return min;
  if (x > max) return max;
  if (x.isNaN) return max;
  return x;
}

/// Whether [a] and [b] hold equal elements in the same order.
bool listEquals<T>(List<T>? a, List<T>? b) {
  if (a == null) return b == null;
  if (b == null || a.length != b.length) return false;
  if (identical(a, b)) return true;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Whether [a] and [b] hold the same elements.
bool setEquals<T>(Set<T>? a, Set<T>? b) {
  if (a == null) return b == null;
  if (b == null || a.length != b.length) return false;
  if (identical(a, b)) return true;
  for (final value in a) {
    if (!b.contains(value)) return false;
  }
  return true;
}

/// Whether [a] and [b] hold the same keys with equal values.
bool mapEquals<K, V>(Map<K, V>? a, Map<K, V>? b) {
  if (a == null) return b == null;
  if (b == null || a.length != b.length) return false;
  if (identical(a, b)) return true;
  for (final key in a.keys) {
    if (!b.containsKey(key) || b[key] != a[key]) return false;
  }
  return true;
}

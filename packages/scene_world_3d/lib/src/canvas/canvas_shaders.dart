import 'package:flutter/foundation.dart'
    show
        ErrorDescription,
        FlutterError,
        FlutterErrorDetails,
        debugPrint,
        internal,
        visibleForTesting;
import 'package:scene_core/src/base/assets.dart' show AssetSource;
import 'package:scene_core/src/generated_assets/generated_asset_lookup.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene_world_3d/src/generated_assets/material_features.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/material/parallax_shaders.dart'
    show materialFeatureCompiledOut;
import 'package:scene_world_3d/src/material/shader_interface.dart'
    show markEngineShaderLibrary;
import 'package:scene_world_3d/src/shaders.dart';

/// Whether [name] is an entry of the canvas bundle (text and 2D) rather than
/// the base one.
@internal
bool isCanvasEntryName(String name) =>
    name.startsWith('Canvas') ||
    name.startsWith('Text') ||
    name.startsWith('StandardText') ||
    name.startsWith('UnlitText');

/// A canvas-bundle entry every build contains, used to tell a bundle this
/// engine can read from one it cannot.
@visibleForTesting
const String canvasBundleProbeName = 'TextVertex';

Future<gpu.ShaderLibrary?>? _canvasLoad;
gpu.ShaderLibrary? _canvasLibrary;

// Set when a load something asked for fails, so callers asking every frame
// do not reload and re-report it.
bool _canvasLoadFailed = false;

// Set once a load completes without a library (the build left it out).
bool _canvasLoadSettled = false;

bool _warnedCompiledOut = false;

/// The canvas shader bundle's key in the generated tree, or null when nothing
/// built it.
@visibleForTesting
Future<String?> resolveCanvasShaderBundleKey({AssetSource? bundle}) async =>
    (await loadGeneratedAssetIndex(bundle)).resolveFirstKey(
      GeneratedAssetFamily.shaderBundle,
      'canvas',
      package: 'flutter_scene',
    );

// Completes with null when the build left the canvas out.
Future<gpu.ShaderLibrary?> _loadCanvasShaderLibrary() =>
    _canvasLoad ??= () async {
      try {
        // The base bundle's markers say whether the build left it out.
        await loadBaseShaderLibrary();
        if (materialFeatureCompiledOut(MaterialFeature.canvas)) {
          throw const _NotBuilt();
        }
        final key = await resolveCanvasShaderBundleKey();
        if (key == null) {
          throw StateError(
            'The text and 2D shaders are missing. flutter_scene\'s build hook '
            'compiles them unless material_features sets canvas to false; '
            'rebuild the app.',
          );
        }
        final library = await gpu.loadShaderLibraryAsync(key);
        if (library == null || library[canvasBundleProbeName] == null) {
          throw StateError(
            'Could not load the canvas shader bundle "$key". It is compiled '
            'for the engine and target that built the app, so rebuild after '
            'changing Flutter versions or platforms.',
          );
        }
        markEngineShaderLibrary(library);
        return _canvasLibrary = library;
      } on _NotBuilt {
        _canvasLoadSettled = true;
        _warnCompiledOut();
        return null;
      } catch (_) {
        _canvasLoad = null;
        rethrow;
      }
    }();

void _warnCompiledOut() {
  if (_warnedCompiledOut) return;
  _warnedCompiledOut = true;
  debugPrint(
    'flutter_scene: text or 2D drawing was asked for, but this build left '
    'it out (material_features: canvas: false), so text draws nothing and '
    '2D canvas calls go to Flutter\'s canvas.',
  );
}

/// The canvas shader library once loaded, else null.
@internal
gpu.ShaderLibrary? get loadedCanvasShaderLibrary => _canvasLibrary;

/// Loads the text and 2D shaders, for `Scene.preload`. Retries after a
/// failure and throws it. Does nothing when the build left them out.
@internal
Future<void> initializeCanvasShaderLibrary() async {
  _canvasLoadFailed = false;
  await _loadCanvasShaderLibrary();
}

/// Whether text and 2D can draw on the GPU now. While they cannot, starts
/// the canvas bundle loading.
@internal
bool canvasShadersReady() {
  if (_canvasLibrary != null) return true;
  requestCanvasShaderLibrary();
  return false;
}

/// Starts the canvas bundle loading without awaiting it, for something that
/// has just started drawing text or 2D. A failure is reported once and not
/// retried from here; the text then draws nothing.
@internal
void requestCanvasShaderLibrary() {
  if (_canvasLibrary != null || _canvasLoad != null || _canvasLoadFailed) {
    return;
  }
  _loadCanvasShaderLibrary().then<void>(
    (_) {},
    onError: (Object error, StackTrace stack) {
      _canvasLoadFailed = true;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_scene',
          context: ErrorDescription(
            'while loading the text and 2D shaders. Text draws nothing '
            'until they load',
          ),
        ),
      );
    },
  );
}

/// Loads the canvas bundle again if a load failed, for a view retrying.
@internal
void retryFailedCanvasShaderLibrary() {
  if (!_canvasLoadFailed) return;
  _canvasLoadFailed = false;
  requestCanvasShaderLibrary();
}

/// Whether the canvas bundle is loading and has not arrived yet.
@internal
bool get canvasShaderLibraryPending =>
    _canvasLoad != null && _canvasLibrary == null && !_canvasLoadSettled;

/// Completes when an in-flight canvas load settles, successfully or not, or
/// null when none is in flight. Never completes with an error.
@internal
Future<void>? get canvasShaderLibraryLoad {
  if (!canvasShaderLibraryPending) return null;
  final load = _canvasLoad!;
  if (!identical(load, _settledSource)) {
    _settledSource = load;
    _settled = load.then<void>((_) {}, onError: (Object _) {});
  }
  return _settled;
}

Future<gpu.ShaderLibrary?>? _settledSource;
Future<void>? _settled;

/// Forgets the loaded bundle and any recorded failure, for tests.
@visibleForTesting
void resetCanvasShaderLibraryForTesting() {
  _canvasLoad = null;
  _canvasLibrary = null;
  _canvasLoadFailed = false;
  _canvasLoadSettled = false;
  _warnedCompiledOut = false;
}

final class _NotBuilt {
  const _NotBuilt();
}

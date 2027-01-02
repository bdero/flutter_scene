import 'package:scene_core/src/base/assets.dart' show AssetSource;
import 'package:scene_core/src/base/foundation.dart'
    show internal, reportEngineError, visibleForTesting;
import 'package:scene_core/src/generated_assets/generated_asset_lookup.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/material/shader_interface.dart'
    show markEngineShaderLibrary;
import 'package:scene_3d/src/shaders.dart';

/// Whether [name] is an entry of the points bundle (points, eye-dome
/// lighting and the splat mask) rather than the base one.
@internal
bool isPointsEntryName(String name) =>
    name.startsWith('Points') ||
    name.startsWith('EyeDome') ||
    name.startsWith('SplatsMask');

/// A points-bundle entry every build contains, used to tell a bundle this
/// engine can read from one it cannot.
@visibleForTesting
const String pointsBundleProbeName = 'PointsVertex';

Future<gpu.ShaderLibrary>? _pointsLoad;
gpu.ShaderLibrary? _pointsLibrary;

// Set when a load something asked for fails, so callers asking every frame
// do not reload and re-report it.
bool _pointsLoadFailed = false;

/// The points shader bundle's key in the generated tree, or null when
/// nothing built it.
@visibleForTesting
Future<String?> resolvePointsShaderBundleKey({AssetSource? bundle}) async =>
    (await loadGeneratedAssetIndex(bundle)).resolveFirstKey(
      GeneratedAssetFamily.shaderBundle,
      'points',
      package: engineAssetPackage,
    );

Future<gpu.ShaderLibrary> _loadPointsShaderLibrary() =>
    _pointsLoad ??= () async {
      try {
        await loadBaseShaderLibrary();
        final key = await resolvePointsShaderBundleKey();
        if (key == null) {
          throw StateError(
            'The point cloud shaders are missing. flutter_scene\'s build '
            'hook compiles them; rebuild the app.',
          );
        }
        final library = await gpu.loadShaderLibraryAsync(key);
        if (library == null || library[pointsBundleProbeName] == null) {
          throw StateError(
            'Could not load the points shader bundle "$key". It is compiled '
            'for the engine and target that built the app, so rebuild after '
            'changing Flutter versions or platforms.',
          );
        }
        markEngineShaderLibrary(library);
        return _pointsLibrary = library;
      } catch (_) {
        _pointsLoad = null;
        rethrow;
      }
    }();

/// The points shader library once loaded, else null.
@internal
gpu.ShaderLibrary? get loadedPointsShaderLibrary => _pointsLibrary;

/// Loads the points shaders, for `Scene.preload`. Retries after a failure
/// and throws it.
@internal
Future<void> initializePointsShaderLibrary() async {
  _pointsLoadFailed = false;
  await _loadPointsShaderLibrary();
}

/// Whether points, eye-dome lighting and the id pass can draw now. While
/// they cannot, starts the points bundle loading.
@internal
bool pointsShadersReady() {
  if (_pointsLibrary != null) return true;
  requestPointsShaderLibrary();
  return false;
}

/// Starts the points bundle loading without awaiting it. A failure is
/// reported once and not retried from here; points then draw nothing.
@internal
void requestPointsShaderLibrary() {
  if (_pointsLibrary != null || _pointsLoad != null || _pointsLoadFailed) {
    return;
  }
  _loadPointsShaderLibrary().then<void>(
    (_) {},
    onError: (Object error, StackTrace stack) {
      _pointsLoadFailed = true;
      reportEngineError(
        error,
        stack,
        context:
            'while loading the point cloud shaders. Points draw nothing '
            'until they load',
      );
    },
  );
}

/// Whether the points bundle is loading and has not arrived yet.
@internal
bool get pointsShaderLibraryPending =>
    _pointsLoad != null && _pointsLibrary == null;

/// Completes when an in-flight points load settles, successfully or not, or
/// null when none is in flight. Never completes with an error.
@internal
Future<void>? get pointsShaderLibraryLoad {
  if (!pointsShaderLibraryPending) return null;
  final load = _pointsLoad!;
  if (!identical(load, _settledSource)) {
    _settledSource = load;
    _settled = load.then<void>((_) {}, onError: (Object _) {});
  }
  return _settled;
}

Future<gpu.ShaderLibrary>? _settledSource;
Future<void>? _settled;

/// Forgets the loaded bundle and any recorded failure, for tests.
@visibleForTesting
void resetPointsShaderLibraryForTesting() {
  _pointsLoad = null;
  _pointsLibrary = null;
  _pointsLoadFailed = false;
}

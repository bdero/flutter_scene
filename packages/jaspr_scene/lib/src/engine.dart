import 'package:jaspr/jaspr.dart';
import 'package:scene_3d/scene.dart' show Scene;

import 'driver/driver_stub.dart'
    if (dart.library.js_interop) 'driver/driver_web.dart'
    as driver;

/// Sets up the engine every scene on a page shares.
///
/// A `SceneView` does this by itself. Use this class to change where the
/// engine's assets are served from, or to make engine objects before any
/// view exists.
abstract final class SceneEngine {
  /// Where the asset build writes, relative to the site's root.
  static const String defaultAssetBase = 'scene/';

  static String _assetBase = defaultAssetBase;
  static bool _eagerShaders = false;
  static Future<void>? _initialized;

  /// The URL the engine's shaders and built assets are fetched from. A
  /// relative one resolves against the document's base URL, which Jaspr's
  /// `Document` sets to the site root.
  ///
  /// Set it before the first view loads.
  static String get assetBase => _assetBase;
  static set assetBase(String value) {
    _checkNotInitialized('assetBase');
    _assetBase = value.endsWith('/') ? value : '$value/';
  }

  /// Whether every shader is fetched when the engine starts. By default
  /// the engine fetches the shaders of each material and effect when a
  /// scene first draws with it, which keeps a page's first load small.
  ///
  /// Set it before the first view loads.
  static bool get eagerShaders => _eagerShaders;
  static set eagerShaders(bool value) {
    _checkNotInitialized('eagerShaders');
    _eagerShaders = value;
  }

  static void _checkNotInitialized(String name) {
    if (_initialized != null) {
      throw StateError(
        'SceneEngine.$name must be set before the engine starts, which the '
        'first SceneView does.',
      );
    }
  }

  /// Whether the engine has started, so scenes, geometry and textures can
  /// be made. Always false on the server.
  static bool get isReady => kIsWeb && Scene.isReadyToRender;

  /// Starts the engine and loads its core shaders.
  ///
  /// Calls share one start. After a failed one the next call tries again.
  /// Throws an [UnsupportedError] on the server.
  static Future<void> ensureInitialized() {
    if (!kIsWeb) {
      throw UnsupportedError('The engine only runs in the browser.');
    }
    return _initialized ??= _initialize();
  }

  static Future<void> _initialize() async {
    try {
      driver.installHost(_assetBase);
      // Before the first scene, since WebGPU acquires its device here, and
      // these two choices only hold for the first call.
      await Scene.preload(
        effects: _eagerShaders,
        shaderVariants: _eagerShaders,
      );
    } catch (_) {
      _initialized = null;
      rethrow;
    }
  }
}

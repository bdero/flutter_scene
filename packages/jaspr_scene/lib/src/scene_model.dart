import 'dart:typed_data';

import 'package:jaspr/jaspr.dart';
import 'package:scene3d/declarative.dart';
import 'package:scene3d/scene.dart' show LoadProgressCallback, Node, loadScene;

import 'driver/driver_stub.dart'
    if (dart.library.js_interop) 'driver/driver_web.dart'
    as driver;
import 'scene_nodes.dart';
import 'scene_scope.dart';

/// A model the asset build converted ahead of time, named by the path of
/// its source (`assets/robot.glb`). It loads faster than a `.glb` imported
/// in the browser.
class BuiltModelSource extends SceneModelSource {
  const BuiltModelSource(this.sourcePath);

  /// The model's source path, relative to the site's package root.
  final String sourcePath;

  @override
  String get cacheKey => 'built:$sourcePath';

  @override
  Future<Uint8List> load() =>
      throw UnsupportedError('A built model has no .glb bytes to load.');

  @override
  Future<Node> createNode() => loadScene(sourcePath);
}

/// A `.glb` fetched from a URL and imported in the browser, such as a file
/// under the site's `web/` directory or one on another host.
class UrlModelSource extends SceneModelSource {
  const UrlModelSource(this.url);

  /// The file's URL. A relative one resolves against the document's base.
  final String url;

  @override
  String get cacheKey => 'url:$url';

  @override
  Future<Uint8List> load() => driver.fetchBytes(url);
}

/// An imported model: loads it and mounts it as a node.
///
/// The component owns a wrapper node carrying the transform props, and the
/// model attaches under it once loaded. Meanwhile [placeholder] (scene
/// components, not HTML) is mounted in its place, and [error] on failure.
/// To hold the whole scene back until its models are in, give the
/// enclosing `SceneView` a `loadingBuilder`, which waits for every model
/// by itself.
///
/// [variant] selects a named `KHR_materials_variants` material variant and
/// can change on rebuild, for a product configurator. [animations] declares
/// which of the model's animations play and how.
///
/// Models are shared: components whose sources have equal cache keys load
/// once, and each mounts its own copy (geometry, textures and materials
/// stay shared on the GPU).
///
/// ```dart
/// SceneModel(
///   'assets/shoe.glb',
///   variant: _colorway,
///   animations: const [SceneAnimationSpec('Spin', speed: 0.5)],
/// )
/// ```
class SceneModel extends SceneNodeBase {
  /// Loads the model the asset build made from [asset], a path under the
  /// site's `assets/` directory.
  const SceneModel(
    String asset, {
    super.key,
    this.variant,
    this.animations = const [],
    this.placeholder,
    this.error,
    this.onLoaded,
    this.onProgress,
    super.name,
    super.position,
    super.rotation,
    super.scale,
    super.transform,
    super.visible,
    super.components,
    super.controller,
    super.onTap,
    super.onHover,
    super.onPointerDown,
    super.onPointerMove,
    super.onPointerUp,
    super.onPointerCancel,
    super.cursor,
    super.children,
  }) : source = const _Unset(),
       _asset = asset,
       _url = null;

  /// Fetches a `.glb` from [url] and imports it in the browser.
  const SceneModel.url(
    String url, {
    super.key,
    this.variant,
    this.animations = const [],
    this.placeholder,
    this.error,
    this.onLoaded,
    this.onProgress,
    super.name,
    super.position,
    super.rotation,
    super.scale,
    super.transform,
    super.visible,
    super.components,
    super.controller,
    super.onTap,
    super.onHover,
    super.onPointerDown,
    super.onPointerMove,
    super.onPointerUp,
    super.onPointerCancel,
    super.cursor,
    super.children,
  }) : source = const _Unset(),
       _asset = null,
       _url = url;

  /// Loads the model from an explicit [SceneModelSource].
  const SceneModel.from(
    this.source, {
    super.key,
    this.variant,
    this.animations = const [],
    this.placeholder,
    this.error,
    this.onLoaded,
    this.onProgress,
    super.name,
    super.position,
    super.rotation,
    super.scale,
    super.transform,
    super.visible,
    super.components,
    super.controller,
    super.onTap,
    super.onHover,
    super.onPointerDown,
    super.onPointerMove,
    super.onPointerUp,
    super.onPointerCancel,
    super.cursor,
    super.children,
  }) : _asset = null,
       _url = null;

  /// Where the model comes from, for [SceneModel.from].
  final SceneModelSource source;
  final String? _asset;
  final String? _url;

  /// The animations to play, declared by name.
  final List<SceneAnimationSpec> animations;

  /// The material variant to select, or null for the model's own
  /// materials. An unknown name logs a warning and keeps them.
  final String? variant;

  /// Builds scene components mounted while the model loads.
  final List<Component> Function(BuildContext context)? placeholder;

  /// Builds scene components mounted when loading fails.
  final List<Component> Function(BuildContext context, Object error)? error;

  /// Called with the model's root node after it mounts.
  final void Function(Node modelRoot)? onLoaded;

  /// Called as the model loads, with the stage it is in and how far along
  /// it is. Elements showing the same model share one load and hear the
  /// same reports. Use it to drive a progress bar on the page.
  ///
  /// Loading stops by itself when the last element showing the model is
  /// removed or given another source.
  final LoadProgressCallback? onProgress;

  SceneModelSource get _source {
    if (_asset case final asset?) return BuiltModelSource(asset);
    if (_url case final url?) return UrlModelSource(url);
    return source;
  }

  SceneModelProps get _modelProps => SceneModelProps(
    source: _source,
    variant: variant,
    animations: animations,
    onLoaded: onLoaded,
    onProgress: onProgress,
  );

  @override
  State<SceneModel> createState() => _SceneModelState();
}

// Stands in for `source` in the constructors that name the model another
// way, which stay const.
class _Unset extends SceneModelSource {
  const _Unset();

  @override
  String get cacheKey => '';

  @override
  Future<Uint8List> load() => throw StateError('No source.');
}

class _SceneModelState extends State<SceneModel>
    with SceneNodeLifecycle<SceneModel> {
  late final SceneModelBinding _model = SceneModelBinding(
    node: node,
    onChanged: () {
      if (mounted) setState(() {});
    },
  );

  @override
  List<Component> get sceneChildren => [
    ...component.children,
    if (_model.isLoading && component.placeholder != null)
      Builder(builder: (context) => .fragment(component.placeholder!(context))),
    if (_model.error != null && component.error != null)
      Builder(
        builder: (context) =>
            .fragment(component.error!(context, _model.error!)),
      ),
  ];

  @override
  void initState() {
    super.initState();
    _model.update(component._modelProps);
  }

  @override
  void didUpdateComponent(SceneModel oldComponent) {
    super.didUpdateComponent(oldComponent);
    _model.update(component._modelProps);
  }

  @override
  void dispose() {
    _model.dispose();
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    // Ties the load into the enclosing view's reveal, once.
    _model.registerLoadGate(SceneScope.maybeOf(context)?.internalChildLoads);
    return buildHost(context);
  }
}

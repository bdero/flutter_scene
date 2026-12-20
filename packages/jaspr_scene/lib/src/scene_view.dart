import 'dart:async';

import 'package:jaspr/dom.dart';
import 'package:jaspr/jaspr.dart';
import 'package:universal_web/web.dart' as web;

import 'scene_view_content.dart';
import 'scene_view_runtime_stub.dart'
    if (dart.library.js_interop) 'scene_view_runtime_web.dart';

/// A canvas that draws a Scene engine scene every display frame.
///
/// [create] builds the scene in the browser, after the engine's shaders have
/// loaded. Where the page is pre-rendered, only the empty canvas is written,
/// so use this inside a `@client` component in static and server mode.
///
/// ```dart
/// SceneView(
///   styles: Styles(width: 100.percent, height: 480.px),
///   create: () {
///     final scene = Scene()
///       ..add(
///         Node(
///           mesh: Mesh(
///             CuboidGeometry(Vector3.all(1)),
///             PhysicallyBasedMaterial(),
///           ),
///         ),
///       );
///     return SceneViewContent(
///       scene: scene,
///       camera: PerspectiveCamera(position: Vector3(2, 2, 4)),
///     );
///   },
/// )
/// ```
///
/// The scene fills the canvas's CSS box, so give the canvas a size through
/// [styles] or [classes]. The engine's shaders and assets are fetched from
/// [assetBase], where `dart run scene3d:build` wrote them.
class SceneView extends StatefulComponent {
  const SceneView({
    required this.create,
    this.onError,
    this.assetBase,
    this.pixelRatio,
    this.id,
    this.classes,
    this.styles,
    this.attributes,
    this.events,
    super.key,
  });

  /// Builds the scene and its camera. Called once, in the browser, and never
  /// while pre-rendering. A later rebuild with another callback does not run
  /// it again, so give the view a new key to start over.
  final FutureOr<SceneViewContent> Function() create;

  /// Called when the engine fails to start or [create] throws. Without it
  /// the error is thrown to the zone.
  final void Function(Object error, StackTrace stackTrace)? onError;

  /// Where the engine's shaders and assets are served, the directory the
  /// asset build wrote into. Defaults to the document's base URL, which is
  /// the site root in a Jaspr app. Every view on a page shares one.
  final Uri? assetBase;

  /// Physical pixels per CSS pixel, or null for the display's own. A smaller
  /// value trades sharpness for speed.
  final double? pixelRatio;

  /// The canvas element's id.
  final String? id;

  /// The canvas element's classes.
  final String? classes;

  /// The canvas element's styles.
  final Styles? styles;

  /// The canvas element's attributes.
  final Map<String, String>? attributes;

  /// Listeners on the canvas element, such as pointer events for a camera.
  final Map<String, EventCallback>? events;

  @override
  State<SceneView> createState() => _SceneViewState();
}

class _SceneViewState extends State<SceneView> {
  final _canvasKey = GlobalNodeKey<web.HTMLCanvasElement>();
  late final _runtime = SceneViewRuntime(_canvasKey);

  @override
  void initState() {
    super.initState();
    if (!kIsWeb) return;
    _runtime.pixelRatio = component.pixelRatio;
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      await _runtime.start(
        create: component.create,
        assetBase: component.assetBase,
      );
    } catch (error, stackTrace) {
      final onError = component.onError;
      if (onError == null) rethrow;
      onError(error, stackTrace);
    }
  }

  @override
  void didUpdateComponent(SceneView oldComponent) {
    super.didUpdateComponent(oldComponent);
    if (kIsWeb) _runtime.pixelRatio = component.pixelRatio;
  }

  @override
  void dispose() {
    if (kIsWeb) _runtime.dispose();
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    return Component.element(
      tag: 'canvas',
      key: _canvasKey,
      id: component.id,
      classes: component.classes,
      styles: component.styles,
      attributes: component.attributes,
      events: component.events,
    );
  }
}

import 'dart:async';

import 'package:jaspr/jaspr.dart';
import 'package:scene3d/declarative.dart';
import 'package:scene3d/scene.dart'
    show
        EnvironmentPreset,
        LightFormer,
        OrbitCameraController,
        Size2D,
        StageBackdrop;

import 'scene_nodes.dart';
import 'scene_scope.dart';

/// Frames, lights and grounds whatever is on it, with no setup.
///
/// A scene component to put at the top of a `SceneView`. Its camera fits
/// [children] to the view, the environment lights them, and they cast a soft
/// shadow on the ground. Input on the canvas turns the camera, unless the view
/// has `cameraInput` off.
///
/// ```dart
/// SceneView(
///   styles: Styles(height: 400.px),
///   builder: (context) => [
///     Stage(children: [SceneModel('assets/shoe.glb', onTap: (_) => buy())]),
///   ],
/// )
/// ```
///
/// The subject is framed when its meshes appear and again when they change,
/// and not as they move. While it is mounted the stage owns the scene's
/// environment and skybox, where its properties ask for one.
class Stage extends StatefulComponent {
  const Stage({
    super.key,
    this.environment,
    this.lightFormers = const [],
    this.backdrop = StageBackdrop.none,
    this.shadow = true,
    this.controller,
    this.azimuth = 0.45,
    this.polar = 0.2,
    this.children = const [],
  });

  /// The environment that lights the stage, downloaded when the stage first
  /// needs it. Null for the scene's own, which is the built-in studio unless
  /// it was set.
  final EnvironmentPreset? environment;

  /// Glowing cards added to the environment, for highlights on glossy
  /// surfaces. Compared by value, so they may be made in `build`.
  final List<LightFormer> lightFormers;

  /// What is behind the subject. Defaults to nothing, which shows the page.
  final StageBackdrop backdrop;

  /// Whether the subject casts a soft shadow on the ground under it.
  final bool shadow;

  /// Turns and zooms the stage's camera. The stage makes its own when null.
  final OrbitCameraController? controller;

  /// The side the subject is first seen from and how far above it the camera
  /// starts, in radians. Ignored with a [controller], which has its own.
  final double azimuth;
  final double polar;

  /// Scene components describing the subject.
  final List<Component> children;

  @override
  State<Stage> createState() => _StageState();
}

class _StageState extends State<Stage> {
  SceneScope? _scope;
  Object? _gatedLoad;

  late final StageBinding _binding = StageBinding(
    viewSize: () => _scope?.internalViewSize() ?? Size2D.zero,
    onError: Zone.current.handleUncaughtError,
  );

  StageProps get _props => StageProps(
    environment: component.environment,
    lightFormers: component.lightFormers,
    backdrop: component.backdrop,
    shadow: component.shadow,
    controller: component.controller,
    azimuth: component.azimuth,
    polar: component.polar,
  );

  @override
  void initState() {
    super.initState();
    _binding.update(_props);
  }

  @override
  void didUpdateComponent(Stage oldComponent) {
    super.didUpdateComponent(oldComponent);
    _binding.update(_props);
  }

  @override
  void deactivate() {
    _binding.detach();
    super.deactivate();
  }

  @override
  void dispose() {
    _binding.dispose();
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    final parent = resolveSceneParent(context);
    final scope = _scope = SceneScope.of(context);
    _binding.attachTo(scope.scene, parent);
    final load = _binding.pendingLoad;
    if (load != null && !identical(load, _gatedLoad)) {
      _gatedLoad = load;
      unawaited(scope.internalChildLoads.add(load));
    }
    return SceneSubtree(parent: _binding.content, children: component.children);
  }
}

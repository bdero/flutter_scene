import 'package:flutter/widgets.dart';

import 'package:flutter_scene/src/widgets/declarative.dart';
import 'package:flutter_scene/src/widgets/scene_view.dart';
import 'package:scene_core/src/base/geometry.dart' show Size2D;
import 'package:scene3d/src/camera_controllers/orbit_camera_controller.dart';
import 'package:scene3d/src/declarative/stage_binding.dart';
import 'package:scene3d/src/light_former.dart';
import 'package:scene3d/src/material/environment_preset.dart';

/// Frames, lights and grounds whatever is on it, with no setup.
///
/// A scene widget to put at the top of a `SceneView`. Its camera fits
/// [children] to the view, the environment lights them, and they cast a soft
/// shadow on the ground. Give it an [OrbitCameraController] and wrap the view
/// in `CameraControls` with the same one to let the user turn them.
///
/// ```dart
/// final orbit = OrbitCameraController();
///
/// CameraControls(
///   controller: orbit,
///   child: SceneView.declarative(
///     children: [
///       Stage(
///         controller: orbit,
///         children: [SceneModel('models/shoe.glb', onTap: (_) => buy())],
///       ),
///     ],
///   ),
/// )
/// ```
///
/// The subject is framed when its meshes appear and again when they change,
/// and not as they move. A camera of the view's own, or one that was in the
/// scene first, is used in place of the stage's. While it is mounted the stage
/// owns the scene's environment and skybox, where its properties ask for one.
/// {@category Widgets}
class Stage extends StatefulWidget {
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
  ///
  /// The scene is lit by its own environment until it arrives, and stays so if
  /// it cannot be downloaded, which is reported. A view with a loading state
  /// waits for it.
  final EnvironmentPreset? environment;

  /// Glowing cards added to the environment, for highlights on glossy
  /// surfaces. Compared by value, so they may be made in `build`.
  final List<LightFormer> lightFormers;

  /// What is behind the subject. Defaults to nothing, which shows what is
  /// behind the view.
  final StageBackdrop backdrop;

  /// Whether the subject casts a soft shadow on the ground under it. A
  /// directional light the scene already has casts it in place of the stage's.
  final bool shadow;

  /// Turns and zooms the stage's camera, which keeps its zoom within reach of
  /// the subject. Null for a camera that stays put.
  final OrbitCameraController? controller;

  /// The side the subject is first seen from and how far above it the camera
  /// starts, in radians. Ignored with a [controller], which has its own.
  final double azimuth;
  final double polar;

  /// Scene widgets describing the subject.
  final List<Widget> children;

  @override
  State<Stage> createState() => _StageState();
}

class _StageState extends State<Stage> {
  SceneScope? _scope;
  Object? _gatedLoad;

  late final StageBinding _binding = StageBinding(
    viewSize: () => _scope?.internalAnchors?.viewSize ?? Size2D.zero,
    onError: (error, stack) => FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'flutter_scene',
        context: ErrorDescription('while loading the environment of a Stage'),
      ),
    ),
  );

  StageProps get _props => StageProps(
    environment: widget.environment,
    lightFormers: widget.lightFormers,
    backdrop: widget.backdrop,
    shadow: widget.shadow,
    controller: widget.controller,
    azimuth: widget.azimuth,
    polar: widget.polar,
  );

  @override
  void initState() {
    super.initState();
    _binding.update(_props);
  }

  @override
  void didUpdateWidget(Stage oldWidget) {
    super.didUpdateWidget(oldWidget);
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
  Widget build(BuildContext context) {
    final parent = resolveSceneParent(context);
    final scope = _scope = SceneScope.maybeOf(context);
    if (scope == null) {
      throw FlutterError('A Stage must be among the children of a SceneView.');
    }
    _binding.attachTo(scope.scene, parent);
    final load = _binding.pendingLoad;
    if (load != null && !identical(load, _gatedLoad)) {
      _gatedLoad = load;
      scope.internalChildLoads?.add(load);
    }
    return SceneSubtree(parent: _binding.content, children: widget.children);
  }
}

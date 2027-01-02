import 'dart:math' as math;

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene3d/src/animation.dart' show AnimationClip;
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/camera_controllers/orbit_camera_controller.dart';
import 'package:scene3d/src/components/camera_component.dart';
import 'package:scene3d/src/components/materials_variants_component.dart';
import 'package:scene3d/src/math_extensions.dart' show smoothingWeight;
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/scene.dart';
import 'package:scene3d/src/view/view_placement.dart';
import 'package:scene3d/src/viewer/ground_shadow.dart';
import 'package:scene3d/src/viewer/model_framing.dart';
import 'package:scene3d/src/viewer/model_view.dart';
import 'package:vector_math/vector_math.dart' show Aabb3, Vector3;

/// The retained half of a viewer of one model, with no UI framework.
///
/// Owns the camera that orbits the model, its framing, the ground shadow and
/// the clip that plays. A shell (the `ModelViewer` widget, the page's viewer
/// element) owns the scene, the loading, the input and the clock. It sets
/// [viewSize] and [model], calls [frame] once both are known, and [tick] on
/// every frame after stepping the scene.
class ModelViewerBinding {
  ModelViewerBinding() {
    cameraNode
      ..addComponent(cameraComponent)
      ..addComponent(orbit);
  }

  /// The vertical field of view of a view that names none, 30 degrees.
  static const double defaultFovRadiansY = math.pi / 6;

  /// The default auto-rotation speed, a full turn in 12 seconds.
  static const double defaultAutoRotateSpeed = 2 * math.pi / 12;

  /// The node that carries the camera and its [orbit].
  final Node cameraNode = Node(name: 'ModelViewer camera');

  /// The viewer's lens.
  final PerspectiveProjection projection = PerspectiveProjection(
    fovRadiansY: defaultFovRadiansY,
  );

  /// The camera on [cameraNode].
  late final CameraComponent cameraComponent = CameraComponent(
    projection: projection,
  );

  /// Turns input into the camera's motion.
  final OrbitCameraController orbit = OrbitCameraController();

  Scene? _scene;
  Node? _model;
  Aabb3? _bounds;
  ModelFraming? _framing;
  GroundShadow? _shadow;
  Size2D _viewSize = Size2D.zero;
  final Map<String, Node> _namedNodes = {};

  AnimationClip? _clip;
  String? _playingName;

  double _fovGoal = defaultFovRadiansY;
  double _fovSettle = 0.0;

  /// The scene the camera and the ground shadow are added to.
  Scene? get scene => _scene;
  set scene(Scene? value) {
    if (identical(value, _scene)) return;
    hideGroundShadow();
    _scene?.remove(cameraNode);
    _scene = value;
    value?.add(cameraNode);
  }

  /// The camera as the scene draws from it.
  NodeCamera get camera => cameraComponent.toCamera();

  /// The model shown, or null while none is.
  ///
  /// Setting it drops what was derived from the last one. The model itself is
  /// the shell's to add to the scene.
  Node? get model => _model;
  set model(Node? value) {
    if (identical(value, _model)) return;
    stop();
    hideGroundShadow();
    _namedNodes.clear();
    _model = value;
    _bounds = null;
    _framing = null;
  }

  /// Takes [value] as a new copy of the model shown, keeping the framing and
  /// the ground shadow.
  void swapModel(Node value) {
    // The old clip went with the old nodes.
    _clip = null;
    _playingName = null;
    _namedNodes.clear();
    _model = value;
  }

  /// How the model is framed, or null before [frame].
  ModelFraming? get framing => _framing;

  /// The names of the material variants the model declares.
  List<String> get variants {
    final model = _model;
    if (model == null) return const [];
    return {
      for (final component in MaterialsVariantsComponent.allOf(model))
        ...component.variants,
    }.toList();
  }

  /// The names of the model's animations.
  List<String> get animations => [
    for (final animation in _model?.parsedAnimations ?? const [])
      animation.name,
  ];

  // ----- framing -----

  /// The view's size in logical pixels.
  Size2D get viewSize => _viewSize;

  /// Takes the view's new [size], and returns whether a framed camera moved.
  ///
  /// The aspect ratio moves the framed distance. The orbit keeps its angles,
  /// its target, and its zoom as a share of that distance.
  bool resize(Size2D size) {
    if (size == _viewSize) return false;
    _viewSize = size;
    final previous = _framing;
    if (previous == null || size.isEmpty) return false;
    final framing = _fit(_fovGoal);
    final zoom = orbit.distanceGoal / previous.distance;
    _applyFraming(framing);
    orbit.jumpTo(distance: framing.distance * zoom);
    return true;
  }

  /// Fits the model's bounds as they are now and puts the camera at [view].
  void frame(ModelView view) {
    _bounds = ModelFraming.boundsOf(_model!) ?? ModelFraming.fallbackBounds;
    _framing = null;
    jumpTo(view);
  }

  /// Fits the model again from its current bounds, easing the camera back to
  /// the framed distance and center. The orbit angles are kept.
  void reframe() {
    _bounds = ModelFraming.boundsOf(_model!) ?? ModelFraming.fallbackBounds;
    final framing = _fit(_fovGoal);
    _applyFraming(framing);
    orbit.moveTo(distance: framing.distance, target: framing.center);
  }

  ModelFraming _fit(double fovRadiansY) => ModelFraming.fit(
    _bounds!,
    fovRadiansY: fovRadiansY,
    aspectRatio: _viewSize.aspectRatio,
  );

  void _applyFraming(ModelFraming framing) {
    _framing = framing;
    orbit
      ..minDistance = framing.minDistance
      ..maxDistance = framing.maxDistance;
    projection
      ..near = framing.near
      ..far = framing.far;
    final bounds = _bounds;
    if (bounds == null) return;
    // The farthest zoom moved, and the shadow must still reach it.
    _shadow?.light.shadowMaxDistance = GroundShadowLayout(
      bounds,
      framing,
    ).shadowMaxDistance;
  }

  // ----- views -----

  /// The camera as it is now.
  ModelView get view => ModelView(
    azimuth: orbit.azimuth,
    polar: orbit.polar,
    distance: orbit.distance,
    target: orbit.target,
    fovRadiansY: projection.fovRadiansY,
  );

  // [view] with its nulls filled from the framing, which is refit when the
  // view changes the lens.
  ModelView _resolve(ModelView view) {
    final fov = view.fovRadiansY ?? defaultFovRadiansY;
    final framing = _framing != null && fov == _fovGoal ? _framing! : _fit(fov);
    _fovGoal = fov;
    _applyFraming(framing);
    return ModelView(
      azimuth: view.azimuth,
      polar: view.polar,
      distance: view.distance ?? framing.distance,
      target: view.target ?? framing.center,
      fovRadiansY: fov,
    );
  }

  /// Eases the camera to [view], the short way around, settling in
  /// [duration] or the orbit's usual damping.
  void animateTo(ModelView view, {Duration? duration}) {
    final resolved = _resolve(view);
    _fovSettle = duration == null
        ? orbit.smoothing
        : duration.inMicroseconds / 1e6;
    orbit.moveTo(
      azimuth: resolved.azimuth,
      polar: resolved.polar,
      distance: resolved.distance,
      target: resolved.target,
      duration: duration,
    );
  }

  /// Moves the camera to [view] at once.
  void jumpTo(ModelView view) {
    final resolved = _resolve(view);
    projection.fovRadiansY = _fovGoal;
    orbit.jumpTo(
      azimuth: resolved.azimuth,
      polar: resolved.polar,
      distance: resolved.distance,
      target: resolved.target,
    );
  }

  /// Whether the lens is still easing toward a view's field of view.
  bool get isLensSettled => projection.fovRadiansY == _fovGoal;

  /// Eases what the scene's own update does not, which is the lens. Returns
  /// whether it moved.
  bool tick(double deltaSeconds) {
    final current = projection.fovRadiansY;
    if (current == _fovGoal) return false;
    final weight = _fovSettle <= 0.0
        ? 1.0
        : smoothingWeight(deltaSeconds, rate: 4.605170185988091 / _fovSettle);
    final next = current + (_fovGoal - current) * weight;
    projection.fovRadiansY = (_fovGoal - next).abs() < 1e-4 ? _fovGoal : next;
    return true;
  }

  // ----- points on the model -----

  /// Where [position] sits in the view, in the space of the model's root, or
  /// of its node [nodeName] when it has one by that name. It fades as
  /// [normal], in the same space, turns away from the camera.
  ViewPlacement place(Vector3 position, {Vector3? normal, String? nodeName}) {
    final model = _model;
    if (model == null) return ViewPlacement.hidden;
    final node = nodeName == null
        ? model
        : _namedNodes[nodeName] ??= model.getChildByName(nodeName) ?? model;
    final transform = node.globalTransform;
    return ViewPlacement.project(
      camera: camera,
      viewSize: _viewSize,
      worldPosition: transform.transformed3(position),
      worldNormal: normal == null ? null : transform.rotated3(normal),
    );
  }

  // ----- animation -----

  /// The animation that is playing, or null when none is.
  // TODO(viewer): Clear the playing name when a clip played once
  // ends. AnimationClip has no completion signal, so the name stays until
  // another clip plays or stop is called.
  String? get playing => _playingName;

  /// Plays the animation [name] from its start, or the model's first for
  /// null, replacing the one playing. An unknown name plays nothing. Returns
  /// whether a clip started.
  bool play(String? name, {bool loop = true}) {
    stop();
    final model = _model;
    if (model == null) return false;
    final animation = name == null
        ? model.parsedAnimations.firstOrNull
        : model.findAnimationByName(name);
    if (animation == null) return false;
    _clip = model.createAnimationClip(animation)
      ..loop = loop
      ..play();
    _playingName = animation.name;
    return true;
  }

  /// Stops the animation that is playing, leaving the model in its pose.
  void stop() {
    final clip = _clip;
    if (clip == null) return;
    clip.stop();
    _model?.removeAnimationClip(clip);
    _clip = null;
    _playingName = null;
  }

  // ----- ground shadow -----

  /// Puts a shadow under the model, fitted to its bounds. Does nothing before
  /// the model is framed.
  void showGroundShadow() {
    hideGroundShadow();
    final scene = _scene;
    final bounds = _bounds;
    final framing = _framing;
    if (scene == null || bounds == null || framing == null) return;
    _shadow = GroundShadow(GroundShadowLayout(bounds, framing))..attach(scene);
  }

  /// Takes the shadow under the model away.
  void hideGroundShadow() {
    final scene = _scene;
    if (scene != null) _shadow?.detach(scene);
    _shadow = null;
  }
}

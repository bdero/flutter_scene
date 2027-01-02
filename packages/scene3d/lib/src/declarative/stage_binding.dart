import 'dart:async' show scheduleMicrotask;
import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart' show Aabb3, Vector3;

import 'package:scene3d/src/camera_controllers/orbit_camera_controller.dart';
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/components/camera_component.dart';
import 'package:scene3d/src/light_former.dart';
import 'package:scene3d/src/material/environment.dart';
import 'package:scene3d/src/material/environment_preset.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/scene.dart';
import 'package:scene3d/src/scene_tick_listener.dart';
import 'package:scene3d/src/sky_environment.dart';
import 'package:scene3d/src/skybox.dart';
import 'package:scene3d/src/viewer/ground_shadow.dart';
import 'package:scene3d/src/viewer/model_framing.dart';

/// What a stage shows behind its subject.
/// {@category Widgets}
enum StageBackdrop {
  /// Nothing, so the view stays transparent where nothing is drawn.
  none,

  /// The environment, out of focus.
  blurred,

  /// The environment with its ground laid out under the subject.
  ground,
}

/// What a declarative stage element declares.
/// {@category Widgets}
@immutable
final class StageProps {
  const StageProps({
    this.environment,
    this.lightFormers = const [],
    this.backdrop = StageBackdrop.none,
    this.shadow = true,
    this.controller,
    this.azimuth = 0.45,
    this.polar = 0.2,
  });

  /// The environment that lights the stage, or null for the built-in studio.
  final EnvironmentPreset? environment;

  /// Glowing cards added to the environment.
  final List<LightFormer> lightFormers;

  /// What is behind the subject.
  final StageBackdrop backdrop;

  /// Whether the subject casts a soft shadow on the ground under it.
  final bool shadow;

  /// Moves the stage's camera, or null for a camera that stays where the
  /// framing put it.
  final OrbitCameraController? controller;

  /// The side the subject is first seen from, in radians, as in
  /// [OrbitCameraController].
  final double azimuth;

  /// How far above the subject the camera starts, in radians.
  final double polar;
}

/// The retained half of a stage element, with no UI framework.
///
/// Frames, lights and grounds whatever is under [content]. A front end
/// forwards its lifecycle here as it does to a node binding. While attached it
/// owns the scene's environment and backdrop, to the extent its props ask for
/// them, and gives back what was there when it leaves.
/// {@category Widgets}
class StageBinding {
  /// Makes a stage. [viewSize] reports the view's size in logical pixels, for
  /// its aspect ratio. [onError] hears of a preset that failed to load.
  StageBinding({required this.viewSize, this.onError}) {
    _rig.addComponent(_camera);
  }

  final Size2D Function() viewSize;
  final void Function(Object error, StackTrace stack)? onError;

  /// The node the subject goes under.
  final Node content = Node(name: 'Stage');

  final Node _rig = Node(name: 'Stage camera');
  final PerspectiveProjection _projection = PerspectiveProjection(
    fovRadiansY: math.pi / 6,
  );
  late final CameraComponent _camera = CameraComponent(projection: _projection);
  late final _StageTicker _ticker = _StageTicker(_tick);

  StageProps _props = const StageProps();
  OrbitCameraController? _orbit;
  Scene? _scene;
  Node? _parent;

  Aabb3? _bounds;
  ModelFraming? _framing;
  Size2D _framedSize = Size2D.zero;
  int _shapes = 0;

  GroundShadow? _shadow;
  bool _lit = false;
  bool _surroundingsDirty = true;

  EnvironmentPreset? _preset;
  EnvironmentMap? _presetMap;
  Future<void>? _presetLoad;
  List<_FormerValues> _formers = const [];

  // What the scene had before, for the props that replace it.
  ({EnvironmentMap? environment, SkyEnvironment? sky})? _heldEnvironment;
  ({Skybox? skybox})? _heldSkybox;

  /// Completes when the environment being loaded has arrived or failed, or
  /// null when none is on its way. Never fails.
  Future<void>? get pendingLoad => _presetLoad;

  /// How the subject is framed, or null until something is on the stage.
  ModelFraming? get framing => _framing;

  /// Applies what changed since the last props.
  void update(StageProps props) {
    final old = _props;
    _props = props;
    if (_orbit == null || !identical(props.controller, old.controller)) {
      _useController(
        props.controller ??
            OrbitCameraController(azimuth: props.azimuth, polar: props.polar),
      );
    }
    if (props.environment != _preset) _loadPreset(props.environment);
    final formers = [for (final f in props.lightFormers) _FormerValues(f)];
    if (!listEquals(formers, _formers)) {
      _formers = formers;
      _surroundingsDirty = true;
    }
    if (props.backdrop != old.backdrop) _surroundingsDirty = true;
    if (props.shadow != old.shadow) _syncShadow();
    _applyIfReady();
  }

  /// Puts the stage in [scene], with its subject under [parent].
  void attachTo(Scene scene, Node parent) {
    if (identical(scene, _scene) && identical(parent, _parent)) return;
    detach();
    _scene = scene;
    _parent = parent;
    parent.add(content);
    scene
      ..add(_rig)
      ..addTickListener(_ticker);
    _surroundingsDirty = true;
    _syncShadow();
    _applyIfReady();
  }

  /// Takes the stage out of its scene, keeping its state for a later
  /// [attachTo].
  void detach() {
    final scene = _scene;
    if (scene == null) return;
    _hideShadow();
    _restoreSurroundings(scene);
    _parent?.remove(content);
    scene
      ..remove(_rig)
      ..removeTickListener(_ticker);
    _scene = null;
    _parent = null;
  }

  /// Takes the stage out of its scene for good.
  void dispose() {
    detach();
    _preset = null;
    final orbit = _orbit;
    if (orbit != null) _rig.removeComponent(orbit);
    _orbit = null;
  }

  void _useController(OrbitCameraController controller) {
    final old = _orbit;
    if (old != null) _rig.removeComponent(old);
    _orbit = controller;
    _rig.addComponent(controller);
    final framing = _framing;
    if (framing != null) _aim(framing, jump: true);
  }

  // ----- framing -----

  void _tick() {
    final scene = _scene;
    if (scene == null) return;
    _frameContent();
    if (!_surroundingsDirty) return;
    _applySurroundings();
    // This frame has settled on its environment already.
    scheduleMicrotask(scene.requestRepaintForChange);
  }

  void _frameContent() {
    final size = viewSize();
    if (size.isEmpty) return;
    final shapes = _shapesOf(content);
    if (shapes != _shapes) {
      _shapes = shapes;
      final bounds = ModelFraming.boundsOf(content);
      if (bounds == null) return;
      final first = _bounds == null;
      _bounds = bounds;
      _frame(size, jump: first);
    } else if (size != _framedSize && _bounds != null) {
      final zoom = _orbit!.distanceGoal / _framing!.distance;
      _frame(size, jump: true, zoom: zoom);
    }
  }

  // Changes as meshes come and go, so content that moves or animates in place
  // leaves the camera alone.
  static int _shapesOf(Node root) {
    var hash = 0;
    for (final node in root.meshNodes) {
      // Order does not matter, and the sum stays within 53 bits on the web.
      hash = (hash + identityHashCode(node.mesh)) & 0xFFFFFFF;
    }
    return hash;
  }

  void _frame(Size2D size, {required bool jump, double zoom = 1.0}) {
    final framing = ModelFraming.fit(
      _bounds!,
      fovRadiansY: _projection.fovRadiansY,
      aspectRatio: size.aspectRatio,
    );
    _framedSize = size;
    _framing = framing;
    _projection
      ..near = framing.near
      ..far = framing.far;
    _aim(framing, jump: jump, zoom: zoom);
    _syncShadow();
    // The ground goes under the subject.
    if (_props.backdrop == StageBackdrop.ground) _surroundingsDirty = true;
  }

  void _aim(ModelFraming framing, {required bool jump, double zoom = 1.0}) {
    final orbit = _orbit!
      ..minDistance = framing.minDistance
      ..maxDistance = framing.maxDistance;
    final distance = framing.distance * zoom;
    if (jump) {
      // Placed now, since a controller added this frame has yet to load.
      orbit
        ..jumpTo(distance: distance, target: framing.center)
        ..update(0);
    } else {
      orbit.moveTo(distance: distance, target: framing.center);
    }
  }

  // ----- shadow -----

  void _syncShadow() {
    _hideShadow();
    final scene = _scene;
    final bounds = _bounds;
    final framing = _framing;
    if (!_props.shadow || scene == null || bounds == null || framing == null) {
      return;
    }
    final shadow = _shadow = GroundShadow(GroundShadowLayout(bounds, framing));
    // It must not catch a pointer meant for what is beside the subject.
    shadow.plane.raycastable = false;
    scene.add(shadow.plane);
    // A light the app set casts onto the plane in place of the stage's own.
    if (scene.directionalLight == null) {
      shadow.light.priority = -1;
      scene.directionalLight = shadow.light;
      _lit = true;
    }
  }

  void _hideShadow() {
    final shadow = _shadow;
    final scene = _scene;
    if (shadow == null || scene == null) return;
    scene.remove(shadow.plane);
    if (_lit && identical(scene.directionalLight, shadow.light)) {
      scene.directionalLight = null;
    }
    _lit = false;
    _shadow = null;
  }

  // ----- surroundings -----

  void _loadPreset(EnvironmentPreset? preset) {
    _preset = preset;
    _presetLoad = null;
    if (preset == null) {
      _presetMap = null;
      _surroundingsDirty = true;
      return;
    }
    // The last environment stays until this one arrives.
    final load = preset.load().then<void>(
      (map) {
        if (_preset != preset) return;
        _presetMap = map;
        _presetLoad = null;
        _surroundingsDirty = true;
        _applyIfReady();
      },
      onError: (Object error, StackTrace stack) {
        if (_preset != preset) return;
        _presetLoad = null;
        onError?.call(error, stack);
      },
    );
    _presetLoad = load;
  }

  // At once where the engine has what it takes, so a new environment shows in
  // the next frame. Otherwise the first frame does it.
  void _applyIfReady() {
    final scene = _scene;
    if (scene == null || !_surroundingsDirty || !Scene.isReadyToRender) return;
    _applySurroundings();
    scene.requestRepaintForChange();
  }

  void _applySurroundings() {
    final scene = _scene!;
    _surroundingsDirty = false;
    final map = _presetMap;
    if (map == null && _formers.isEmpty) {
      _restoreEnvironment(scene);
    } else {
      _heldEnvironment ??= (
        environment: scene.environment,
        sky: scene.skyEnvironment,
      );
      if (_formers.isEmpty) {
        scene
          ..skyEnvironment = null
          ..environment = map;
      } else {
        scene.skyEnvironment = SkyEnvironment(
          EnvironmentSkySource(environment: map ?? _ownEnvironment(scene)),
          lightFormers: [for (final former in _formers) former.toFormer()],
        );
      }
    }
    final backdrop = _props.backdrop;
    if (backdrop == StageBackdrop.none) {
      _restoreSkybox(scene);
      return;
    }
    _heldSkybox ??= (skybox: scene.skybox);
    // The environment without the formers, which are lights and not scenery.
    final shown = map ?? _ownEnvironment(scene);
    final shadow = _shadow?.layout;
    final framing = _framing;
    scene.skybox = Skybox(
      backdrop == StageBackdrop.blurred || framing == null
          ? EnvironmentSkySource(blurriness: 0.4, environment: shown)
          : GroundedSkySource(
              center:
                  shadow?.planeCenter ??
                  Vector3(framing.center.x, _bounds!.min.y, framing.center.z),
              // In proportion to the subject, so the backdrop suits a watch
              // and a car alike, and the camera stays well inside.
              height: framing.radius * 3.0,
              radius: framing.maxDistance * 4.0,
              environment: shown,
            ),
    );
  }

  // The environment the scene would be lit by without the stage.
  EnvironmentMap _ownEnvironment(Scene scene) =>
      _heldEnvironment?.environment ?? Material.getDefaultEnvironmentMap();

  void _restoreSurroundings(Scene scene) {
    _restoreEnvironment(scene);
    _restoreSkybox(scene);
  }

  void _restoreEnvironment(Scene scene) {
    final held = _heldEnvironment;
    if (held == null) return;
    scene
      ..skyEnvironment = held.sky
      ..environment = held.environment;
    _heldEnvironment = null;
  }

  void _restoreSkybox(Scene scene) {
    final held = _heldSkybox;
    if (held == null) return;
    scene.skybox = held.skybox;
    _heldSkybox = null;
  }
}

// Runs ahead of every component, and from the first frame, where a component
// of its own would sit out the frame it loads in with the camera unplaced.
class _StageTicker extends SceneTickListener {
  const _StageTicker(this.onTick);

  final void Function() onTick;

  @override
  void beforeTick(double deltaSeconds) => onTick();
}

// A light former's settings at one moment, so a rebuild that declares the same
// ones does not bake the environment again.
@immutable
class _FormerValues {
  _FormerValues(LightFormer former)
    : shape = former.shape,
      numbers = [
        ...former.position.storage,
        ...former.color.storage,
        former.width,
        former.height,
        former.roll,
        former.intensity,
        former.softness,
      ];

  final LightFormerShape shape;
  final List<double> numbers;

  LightFormer toFormer() => LightFormer(
    shape: shape,
    position: Vector3(numbers[0], numbers[1], numbers[2]),
    color: Vector3(numbers[3], numbers[4], numbers[5]),
    width: numbers[6],
    height: numbers[7],
    roll: numbers[8],
    intensity: numbers[9],
    softness: numbers[10],
  );

  @override
  bool operator ==(Object other) =>
      other is _FormerValues &&
      other.shape == shape &&
      listEquals(other.numbers, numbers);

  @override
  int get hashCode => Object.hash(shape, Object.hashAll(numbers));
}

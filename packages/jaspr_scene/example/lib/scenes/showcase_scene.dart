import 'package:jaspr/dom.dart';
import 'package:jaspr/jaspr.dart';
import 'package:jaspr_scene/scene.dart';
import 'package:universal_web/web.dart' as web;

import '../finishes.dart';

/// A lit floor with a row of spheres and a spinning cube.
///
/// Everything the scene draws is declared in [build]. Picking a sphere
/// rebuilds this component, and only what changed reaches the engine.
class ShowcaseScene extends StatefulComponent {
  const ShowcaseScene({this.picked, super.key});

  /// The index of the picked sphere, or null.
  final int? picked;

  @override
  State<ShowcaseScene> createState() => _ShowcaseSceneState();
}

class _ShowcaseSceneState extends State<ShowcaseScene> {
  // Engine objects are made once and kept here. Scene components compare
  // them by identity, so a rebuild with the same ones changes nothing.
  final _orbit = OrbitCameraController(
    target: Vector3(0, 0.5, 0),
    distance: 6.4,
    azimuth: 0.45,
    polar: 0.38,
    minDistance: 2.5,
    maxDistance: 14,
  );
  late final List<SceneComponent> _camera = [CameraComponent(), _orbit];
  final List<SceneComponent> _sun = [
    DirectionalLightComponent.aimed(
      DirectionalLight(castsShadow: true, shadowMaxDistance: 20),
      Vector3(-0.4, -1, -0.35),
    ),
  ];
  late final List<SceneComponent> _spin = [_Spin()];

  final _floor = PlaneGeometry(width: 9, depth: 9);
  final _floorMaterial = PhysicallyBasedMaterial()
    ..baseColorFactor = Vector4(0.55, 0.57, 0.6, 1)
    ..roughnessFactor = 0.9;
  final _sphere = SphereGeometry(radius: 0.38);
  final List<PhysicallyBasedMaterial> _finishes = [
    for (var i = 0; i < kFinishes.length; i++)
      PhysicallyBasedMaterial()
        ..baseColorFactor = Vector4(0.95, 0.64, 0.54, 1)
        ..metallicFactor = i.isEven ? 1 : 0
        ..roughnessFactor = 0.1 + 0.2 * i,
  ];
  final _cube = CuboidGeometry(Vector3.all(0.8));
  final _cubeMaterial = PhysicallyBasedMaterial()
    ..baseColorFactor = Vector4(0.2, 0.55, 0.95, 1)
    ..roughnessFactor = 0.35;

  SceneScope? _scope;
  int _frames = 0;

  // A page test waits for this before it reads the canvas.
  void _onFrame() {
    if (++_frames == 2) {
      web.document.documentElement!.setAttribute('data-scene', 'ready');
    }
  }

  @override
  void dispose() {
    _scope?.frame.removeListener(_onFrame);
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    final scope = SceneScope.of(context);
    if (!identical(scope.frame, _scope?.frame)) {
      _scope?.frame.removeListener(_onFrame);
      scope.frame.addListener(_onFrame);
    }
    _scope = scope;

    return .fragment([
      // The canvas's pointer, wheel and key input drives this controller,
      // since it sits on the scene's camera node.
      SceneNode(name: 'camera', components: _camera),
      SceneNode(name: 'sun', components: _sun),
      SceneMesh(name: 'floor', geometry: _floor, material: _floorMaterial),
      for (final (index, material) in _finishes.indexed)
        SceneMesh(
          name: 'sphere$index',
          geometry: _sphere,
          material: material,
          position: Vector3(-2.0 + index, 0.38, 0.9),
          // The picked sphere lifts off the floor and gets a label.
          scale: index == component.picked ? Vector3.all(1.25) : null,
          children: [
            if (index == component.picked)
              SceneAnchor(
                offset: Vector3(0, 0.75, 0),
                child: span(classes: 'label', [.text(kFinishes[index])]),
              ),
          ],
        ),
      SceneNode(
        position: Vector3(0, 0.9, -0.9),
        children: [
          SceneMesh(
            name: 'cube',
            geometry: _cube,
            material: _cubeMaterial,
            // Motion every frame belongs in a component, not in a rebuild.
            components: _spin,
          ),
        ],
      ),
    ]);
  }
}

/// Turns its node at a steady rate.
class _Spin extends SceneComponent {
  double _angle = 0;

  // The view may draw on demand, so say that this keeps moving.
  @override
  bool get requiresContinuousTick => true;

  @override
  void update(double deltaSeconds) {
    _angle += deltaSeconds * 0.9;
    node.rotation =
        Quaternion.axisAngle(Vector3(0, 1, 0), _angle) *
        Quaternion.axisAngle(Vector3(1, 0, 0), 0.5);
  }
}

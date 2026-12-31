import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_scene/scene.dart' hide Material;
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_panel.dart';

/// Light in the air. Two lasers cross a dark room, one bent by a turning
/// block of glass and one bounced between mirrors, under a spot whose cookie
/// shows in its beam and a pair of lamps that glow. A settings panel
/// (bottom-left) sets how thick the air is.
class ExampleLightBeams extends StatefulWidget {
  const ExampleLightBeams({super.key});

  @override
  ExampleLightBeamsState createState() => ExampleLightBeamsState();
}

/// Turns the owning node about its Z axis.
class _SpinComponent extends Component {
  _SpinComponent(this.at, this.speed);

  final vm.Vector3 at;
  final double speed;
  double _elapsed = 0.0;

  @override
  void update(double deltaSeconds) {
    _elapsed += deltaSeconds;
    node.localTransform =
        vm.Matrix4.translation(at) * vm.Matrix4.rotationZ(_elapsed * speed);
  }
}

// A clear block with some thickness, which is what bends a beam.
final _glassDefinition = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {PhysicallyBasedFeature.transmission},
);

class ExampleLightBeamsState extends State<ExampleLightBeams> {
  Scene scene = Scene();
  final List<BeamComponent> beams = [];

  @override
  void initState() {
    scene.environmentIntensity = 0.05;
    scene.directionalLight = null;
    scene.godRays
      ..enabled = true
      ..density = 0.35
      ..anisotropy = 0.3;
    // The beams are far brighter than the room, which is what bloom is for.
    scene.postProcess.bloom.enabled = true;

    PhysicallyBasedMaterial matte(double r, double g, double b) =>
        PhysicallyBasedMaterial()
          ..baseColorFactor = vm.Vector4(r, g, b, 1)
          ..roughnessFactor = 0.85
          ..metallicFactor = 0.0;
    Node box(
      vm.Vector3 size,
      vm.Vector3 at,
      PhysicallyBasedMaterial material,
    ) => Node(
      mesh: Mesh(CuboidGeometry(size), material),
      localTransform: vm.Matrix4.translation(at),
    );

    // A floor, a ceiling and three walls.
    scene
      ..add(
        box(
          vm.Vector3(24, 0.4, 24),
          vm.Vector3(0, -0.2, 0),
          matte(0.16, 0.16, 0.18),
        ),
      )
      ..add(
        box(
          vm.Vector3(24, 8, 0.4),
          vm.Vector3(0, 4, -8),
          matte(0.2, 0.2, 0.22),
        ),
      )
      ..add(
        box(
          vm.Vector3(0.4, 8, 24),
          vm.Vector3(-9, 4, 0),
          matte(0.2, 0.2, 0.22),
        ),
      )
      ..add(
        box(vm.Vector3(0.4, 8, 24), vm.Vector3(9, 4, 0), matte(0.2, 0.2, 0.22)),
      )
      ..add(
        box(
          vm.Vector3(24, 0.4, 24),
          vm.Vector3(0, 8.2, 0),
          matte(0.12, 0.12, 0.14),
        ),
      );

    // A red laser across the room, through a block of glass that turns.
    final glass = PhysicallyBasedMaterial(definition: _glassDefinition)
      ..baseColorFactor = vm.Vector4(0.85, 0.95, 1.0, 1.0)
      ..roughnessFactor = 0.05
      ..transmission = 0.95
      ..thickness = 1.0
      ..ior = 1.5;
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(1.2, 2.0, 2.2)), glass))
        ..addComponent(_SpinComponent(vm.Vector3(-1.5, 1.5, 1.5), 0.35)),
    );
    final red = BeamComponent(
      color: vm.Vector3(1.0, 0.08, 0.05),
      intensity: 6.0,
      direction: vm.Vector3(1, 0, 0),
      glow: 15.0,
      glowRadius: 0.35,
    );
    scene.add(
      Node(localTransform: vm.Matrix4.translation(vm.Vector3(-8.6, 1.5, 1.5)))
        ..addComponent(red),
    );

    // A green one, bounced between two mirrors.
    final mirror = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.95, 0.95, 0.95, 1)
      ..roughnessFactor = 0.03
      ..metallicFactor = 1.0;
    scene
      ..add(
        Node(
          mesh: Mesh(CuboidGeometry(vm.Vector3(2.4, 2.4, 0.1)), mirror),
          localTransform:
              vm.Matrix4.translation(vm.Vector3(5.5, 2.2, -5.5)) *
              vm.Matrix4.rotationY(-pi / 4),
        ),
      )
      ..add(
        Node(
          mesh: Mesh(CuboidGeometry(vm.Vector3(2.4, 2.4, 0.1)), mirror),
          localTransform:
              vm.Matrix4.translation(vm.Vector3(5.5, 2.2, 4.5)) *
              vm.Matrix4.rotationY(-3 * pi / 4 + 0.1),
        ),
      );
    final green = BeamComponent(
      color: vm.Vector3(0.1, 1.0, 0.2),
      intensity: 6.0,
      direction: vm.Vector3(1, 0, 0),
      glow: 15.0,
      glowRadius: 0.35,
    );
    scene.add(
      Node(localTransform: vm.Matrix4.translation(vm.Vector3(-8.6, 2.2, -5.5)))
        ..addComponent(green),
    );
    beams.addAll([red, green]);

    // A spot overhead whose window cookie and a ball's shadow show in its
    // beam.
    scene
      ..add(
        Node(localTransform: vm.Matrix4.translation(vm.Vector3(1.5, 7.5, -3)))
          ..addComponent(
            SpotLightComponent(
              ProjectorLight(
                color: vm.Vector3(1.0, 0.92, 0.8),
                intensity: 220.0,
                range: 14.0,
                outerConeAngle: 0.4,
                castsShadow: true,
                cookiePattern: SpotCookiePattern.window,
                volumetricScattering: 1.0,
              ),
            ),
          ),
      )
      ..add(
        Node(
          mesh: Mesh(SphereGeometry(radius: 0.6), matte(0.7, 0.5, 0.3)),
          localTransform: vm.Matrix4.translation(vm.Vector3(1.9, 3.4, -3)),
        ),
      );

    // Two lamps that glow.
    for (final (x, tint) in [
      (-6.0, vm.Vector3(1.0, 0.7, 0.35)),
      (7.0, vm.Vector3(0.45, 0.65, 1.0)),
    ]) {
      scene.add(
        Node(localTransform: vm.Matrix4.translation(vm.Vector3(x, 5.0, -6.5)))
          ..addComponent(
            PointLightComponent(
              PointLight(
                color: tint,
                intensity: 6.0,
                range: 5.0,
                radius: 0.15,
                volumetricScattering: 1.0,
              ),
            ),
          ),
      );
    }

    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        SceneView(
          scene,
          cameraBuilder: (elapsed) {
            final t = elapsed.inMicroseconds / 1e6 * 0.12;
            return PerspectiveCamera(
              position: vm.Vector3(sin(t) * 5, 3.4, 13 + cos(t) * 1.5),
              target: vm.Vector3(0, 2.4, 0),
            );
          },
        ),
        ExampleOverlay.bottomLeftPanel(
          child: _SettingsPanel(
            rays: scene.godRays,
            beams: beams,
            onChanged: () => setState(() {}),
          ),
        ),
      ],
    );
  }
}

/// Sliders for the air and the lasers.
class _SettingsPanel extends StatelessWidget {
  const _SettingsPanel({
    required this.rays,
    required this.beams,
    required this.onChanged,
  });

  final GodRaysSettings rays;
  final List<BeamComponent> beams;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return ExamplePanelCard(
      icon: Icons.flare,
      title: 'Light in the air',
      width: 320,
      maxBodyHeight: 320,
      body: DefaultTextStyle(
        style: const TextStyle(color: Colors.white, fontSize: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'God rays',
                style: TextStyle(color: Colors.white, fontSize: 12),
              ),
              value: rays.enabled,
              onChanged: (value) {
                rays.enabled = value;
                onChanged();
              },
            ),
            _slider('Air density', rays.density, 0.0, 1.5, (v) {
              rays.density = v;
              onChanged();
            }),
            _slider('March size', rays.resolutionScale, 0.25, 1.0, (v) {
              rays.resolutionScale = v;
              onChanged();
            }),
            _slider('Laser power', beams.first.intensity, 0.0, 20.0, (v) {
              for (final beam in beams) {
                beam.intensity = v;
              }
              onChanged();
            }),
            _slider('Laser glow', beams.first.glow, 0.0, 200.0, (v) {
              for (final beam in beams) {
                beam.glow = v;
              }
              onChanged();
            }),
            _slider('Glow radius', beams.first.glowRadius, 0.05, 2.0, (v) {
              for (final beam in beams) {
                beam.glowRadius = v;
              }
              onChanged();
            }),
          ],
        ),
      ),
    );
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) {
    return Row(
      children: [
        SizedBox(width: 92, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(value.toStringAsFixed(2), textAlign: TextAlign.right),
        ),
      ],
    );
  }
}

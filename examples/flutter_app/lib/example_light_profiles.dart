// Measured light profiles, a lamp's intensity by angle, read from the IES files
// luminaire makers publish. The five lamps are the same point light at the same
// intensity, and only the profile differs.

import 'dart:math' as math;

import 'package:flutter/material.dart' hide Material;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';

class ExampleLightProfiles extends StatefulWidget {
  const ExampleLightProfiles({super.key});

  @override
  State<ExampleLightProfiles> createState() => _ExampleLightProfilesState();
}

class _ExampleLightProfilesState extends State<ExampleLightProfiles> {
  static const _spacing = 2.2;

  final Scene scene = Scene();
  final List<({String name, LightProfile profile, PointLight light, Node node})>
  _lamps = [];

  bool _profiles = true;
  double _intensity = 5;
  double _tilt = 0;
  // A lopsided lamp throws towards its +Z, so a quarter turn aims it along the
  // wall.
  double _turn = math.pi / 2;
  double _distance = 0.3;

  @override
  void initState() {
    super.initState();
    _build();
    _update();
  }

  void _build() {
    final plaster = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.72, 0.68, 0.62, 1)
      ..metallicFactor = 0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0;
    final wood = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.24, 0.14, 0.08, 1)
      ..metallicFactor = 0
      ..roughnessFactor = 0.35
      ..vertexColorWeight = 0;
    final bulb = UnlitMaterial()..baseColorFactor = vm.Vector4(4, 3.4, 2.6, 1);
    void place(
      vm.Vector3 size,
      PhysicallyBasedMaterial material,
      vm.Vector3 at,
    ) => scene.add(
      Node(
        mesh: Mesh(CuboidGeometry(size), material),
        localTransform: vm.Matrix4.translation(at),
      ),
    );
    place(vm.Vector3(16, 4.4, 0.2), plaster, vm.Vector3(0, 2.2, -0.1));
    place(vm.Vector3(16, 0.2, 9), wood, vm.Vector3(0, -0.1, 4.5));

    for (final (i, MapEntry(key: name, value: file))
        in _files.entries.indexed) {
      final light = PointLight(color: vm.Vector3(1, 0.83, 0.62), range: 14);
      final node = Node(
        mesh: Mesh(SphereGeometry(radius: 0.05), bulb),
        localTransform: vm.Matrix4.translationValues(
          (i - (_files.length - 1) / 2) * _spacing,
          2.7,
          _distance,
        ),
      )..addComponent(PointLightComponent(light));
      scene.add(node);
      _lamps.add((
        name: name,
        profile: LightProfile.fromIes(file),
        light: light,
        node: node,
      ));
    }
  }

  void _update() {
    for (final (:light, :node, :profile, name: _) in _lamps) {
      light
        ..intensity = _intensity
        ..profile = _profiles ? profile : null;
      final at = node.localTransform.getTranslation();
      // Turned around the vertical, then tilted from straight down towards the
      // room.
      node.localTransform = vm.Matrix4.translationValues(at.x, at.y, _distance)
        ..rotateX(-_tilt)
        ..rotateY(_turn);
    }
  }

  @override
  void dispose() {
    scene.removeAll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: SceneView(
          scene,
          cameraBuilder: (elapsed) {
            final sway = math.sin(elapsed.inMicroseconds / 1e6 * 0.2);
            return PerspectiveCamera(
              position: vm.Vector3(2.5 * sway, 2, 8.5),
              target: vm.Vector3(0.6 * sway, 1.7, 0),
            );
          },
          onTick: (elapsed, deltaSeconds) => exampleSettings.applyTo(scene),
        ),
      ),
      ExampleOverlay.bottomLeftPanel(
        child: ExamplePanelCard(
          icon: Icons.light,
          title: 'Light profiles',
          width: 340,
          body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  for (final lamp in _lamps)
                    Expanded(
                      child: Column(
                        children: [
                          AspectRatio(
                            aspectRatio: 1,
                            child: CustomPaint(
                              painter: _ProfilePainter(
                                _profiles ? lamp.profile : null,
                                _turn,
                              ),
                            ),
                          ),
                          Text(
                            lamp.name,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Profiles',
                  style: TextStyle(color: Colors.white),
                ),
                value: _profiles,
                onChanged: (on) => _set(() => _profiles = on),
              ),
              _slider('Intensity', _intensity, 0, 20, (v) => _intensity = v),
              _slider('Turn', _turn, 0, 2 * math.pi, (v) => _turn = v),
              _slider('Tilt', _tilt, 0, math.pi / 2, (v) => _tilt = v),
              _slider('Distance', _distance, 0.1, 1.5, (v) => _distance = v),
            ],
          ),
        ),
      ),
    ],
  );

  void _set(VoidCallback change) => setState(() {
    change();
    _update();
  });

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) => Row(
    children: [
      SizedBox(
        width: 64,
        child: Text(label, style: const TextStyle(color: Colors.white)),
      ),
      Expanded(
        child: Slider(
          value: value,
          min: min,
          max: max,
          onChanged: (v) => _set(() => onChanged(v)),
        ),
      ),
    ],
  );
}

/// The polar curve printed on a luminaire's data sheet, further from the
/// middle where the lamp is brighter in that direction, seen facing the wall.
/// A null profile is a circle.
class _ProfilePainter extends CustomPainter {
  const _ProfilePainter(this.profile, this.turn);

  final LightProfile? profile;
  final double turn;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide * 0.42;
    final grid = Paint()
      ..color = Colors.white24
      ..style = PaintingStyle.stroke;
    canvas
      ..drawCircle(center, radius, grid)
      ..drawCircle(center, radius / 2, grid);

    const steps = 180;
    final path = Path();
    for (var i = 0; i <= steps * 2; i++) {
      final angle = math.pi * i / steps;
      // Down is the axis. The first half goes up the right side, the wall's +X.
      final right = math.pi / 2 - turn;
      final sample = switch (profile) {
        null => 1.0,
        final profile when i <= steps => profile.intensityAt(angle, right),
        final profile => profile.intensityAt(
          2 * math.pi - angle,
          right + math.pi,
        ),
      };
      final point =
          center + Offset(math.sin(angle), math.cos(angle)) * (radius * sample);
      if (i == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    canvas
      ..drawPath(path, Paint()..color = const Color(0x55FFC76B))
      ..drawPath(
        path,
        Paint()
          ..color = const Color(0xFFFFC76B)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
  }

  @override
  bool shouldRepaint(_ProfilePainter old) =>
      old.profile != profile || old.turn != turn;
}

const _files = {
  'Pin spot': '''
IESNA:LM-63-2002
[TEST] Example data
[LUMINAIRE] Pin spot
TILT=NONE
1 -1 1 15 1 1 2 0 0 0
1 1 10
0 1 2 3 4 5 6 8 10 15
20 30 45 60 90
0
20126 18265 13657 8428 4314 1859 710 147 101 74
50 19 7 6 0
''',
  'Wide flood': '''
IESNA:LM-63-2002
[TEST] Example data
[LUMINAIRE] Wide flood
TILT=NONE
1 -1 1 19 1 1 2 0 0 0
1 1 10
0 5 10 15 20 25 30 35 40 45
50 55 60 65 70 75 80 85 90
0
900 895 880 854 820 777 725 667 603 535
464 391 318 247 180 119 65 23 0
''',
  'Batwing': '''
IESNA:LM-63-2002
[TEST] Example data
[LUMINAIRE] Batwing
TILT=NONE
1 -1 1 19 1 1 2 0 0 0
1 1 10
0 5 10 15 20 25 30 35 40 45
50 55 60 65 70 75 80 85 90
0
260 260 263 286 376 605 1000 1420 1599 1391
942 519 261 145 96 68 45 23 0
''',
  'Up and down': '''
IESNA:LM-63-2002
[TEST] Example data
[LUMINAIRE] Up and down
TILT=NONE
1 -1 1 37 1 1 2 0 0 0
1 1 10
0 5 10 15 20 25 30 35 40 45
50 55 60 65 70 75 80 85 90 95
100 105 110 115 120 125 130 135 140 145
150 155 160 165 170 175 180
0
1320 1276 1153 972 763 556 376 236 138 77
44 29 23 21 20 20 20 20 20 20
20 20 20 21 23 29 44 77 138 236
376 556 763 972 1153 1276 1320
''',
  'Wall washer': '''
IESNA:LM-63-2002
[TEST] Example data
[LUMINAIRE] Wall washer
TILT=NONE
1 -1 1 19 9 1 2 0 0 0
1 1 10
0 5 10 15 20 25 30 35 40 45
50 55 60 65 70 75 80 85 90
0 22.5 45 67.5 90 112.5 135 157.5 180
123 162 235 359 546 800 1104 1416 1680 1836
1845 1705 1447 1128 808 531 320 175 84
123 158 219 315 451 624 816 996 1129 1183
1145 1021 840 637 446 288 170 91 41
123 147 181 224 273 322 362 383 382 356
311 254 195 141 96 62 36 18 5
123 133 143 150 153 150 142 130 115 99
83 68 55 44 34 25 16 8 0
123 122 118 111 104 96 88 80 73 66
59 52 45 38 31 23 16 8 0
123 113 104 96 90 84 79 74 69 64
58 52 45 38 31 23 16 8 0
123 107 97 91 86 82 78 74 69 64
58 52 45 38 31 23 16 8 0
123 104 95 89 85 82 78 74 69 64
58 52 45 38 31 23 16 8 0
123 103 94 89 85 82 78 74 69 64
58 52 45 38 31 23 16 8 0
''',
};

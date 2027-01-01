// Motion blur on an orbiting camera and a ring of spinning blocks. Camera
// motion is rebuilt from depth; turn object motion on to blur the blocks by
// their own movement as well.

import 'dart:math' as math;

import 'package:flutter/material.dart' hide Material;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';

class ExampleMotionBlur extends StatefulWidget {
  const ExampleMotionBlur({super.key});

  @override
  State<ExampleMotionBlur> createState() => _ExampleMotionBlurState();
}

class _ExampleMotionBlurState extends State<ExampleMotionBlur> {
  final Scene scene = Scene();
  final Node _ring = Node();
  final PerspectiveCamera _camera = PerspectiveCamera(
    position: vm.Vector3(0, 3, 9),
    target: vm.Vector3(0, 0.8, 0),
  );
  double _orbitSpeed = 0.6;
  double _spinSpeed = 2.5;

  MotionBlurSettings get _blur => scene.postProcess.motionBlur;

  @override
  void initState() {
    super.initState();
    _blur
      ..enabled = true
      ..objectMotion = true;

    final floor = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.22, 0.24, 0.28, 1)
      ..roughnessFactor = 0.8
      ..vertexColorWeight = 0.0;
    scene.add(Node(mesh: Mesh(PlaneGeometry(width: 24, depth: 24), floor)));

    const count = 10;
    for (var i = 0; i < count; i++) {
      final angle = i / count * math.pi * 2;
      final hue = HSVColor.fromAHSV(1, i / count * 360, 0.75, 0.95).toColor();
      final material = PhysicallyBasedMaterial()
        ..baseColorFactor = vm.Vector4(hue.r, hue.g, hue.b, 1)
        ..roughnessFactor = 0.35
        ..vertexColorWeight = 0.0;
      _ring.add(
        Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.5, 1.6, 0.5)), material))
          ..localTransform = vm.Matrix4.translation(
            vm.Vector3(math.cos(angle) * 3, 0.8, math.sin(angle) * 3),
          ),
      );
    }
    scene.add(_ring);
    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(intensity: 3.0, castsShadow: true),
          vm.Vector3(-0.4, -1.0, -0.5),
        ),
      ),
    );
  }

  @override
  void dispose() {
    scene.removeAll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: SceneView(
            scene,
            camera: _camera,
            onTick: (elapsed, deltaSeconds) {
              final t = elapsed.inMicroseconds / 1e6;
              final orbit = t * _orbitSpeed;
              _camera.position = vm.Vector3(
                math.sin(orbit) * 9,
                3,
                math.cos(orbit) * 9,
              );
              _ring.localTransform = vm.Matrix4.rotationY(t * _spinSpeed);
              _ring.markBoundsDirty();
              exampleSettings.applyTo(scene);
            },
          ),
        ),
        ExampleOverlay.bottomLeftPanel(
          child: ExamplePanelCard(
            icon: Icons.blur_linear,
            title: 'Motion blur',
            maxBodyHeight: 320,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _Switch(
                  label: 'Motion blur',
                  value: _blur.enabled,
                  onChanged: (v) => setState(() => _blur.enabled = v),
                ),
                _Switch(
                  label: 'Object motion',
                  value: _blur.objectMotion,
                  onChanged: (v) => setState(() => _blur.objectMotion = v),
                ),
                _Slider(
                  label: 'Shutter',
                  value: _blur.shutter,
                  min: 0,
                  max: 1,
                  onChanged: (v) => setState(() => _blur.shutter = v),
                ),
                _Slider(
                  label: 'Samples',
                  value: _blur.sampleCount.toDouble(),
                  min: 2,
                  max: 16,
                  onChanged: (v) =>
                      setState(() => _blur.sampleCount = v.round()),
                ),
                _Slider(
                  label: 'Orbit speed',
                  value: _orbitSpeed,
                  min: 0,
                  max: 2,
                  onChanged: (v) => setState(() => _orbitSpeed = v),
                ),
                _Slider(
                  label: 'Spin speed',
                  value: _spinSpeed,
                  min: 0,
                  max: 8,
                  onChanged: (v) => setState(() => _spinSpeed = v),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Switch extends StatelessWidget {
  const _Switch({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => SwitchListTile(
    dense: true,
    contentPadding: EdgeInsets.zero,
    title: Text(label, style: const TextStyle(color: Colors.white)),
    value: value,
    onChanged: onChanged,
  );
}

class _Slider extends StatelessWidget {
  const _Slider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 110,
          child: Text(label, style: const TextStyle(color: Colors.white)),
        ),
        Expanded(
          child: Slider(value: value, min: min, max: max, onChanged: onChanged),
        ),
      ],
    );
  }
}

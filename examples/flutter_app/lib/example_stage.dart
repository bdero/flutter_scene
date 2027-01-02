import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_scene/scene.dart' hide Material;
import 'package:vector_math/vector_math.dart' as vm;

/// A car on a [Stage], with labels anchored to its parts.
///
/// The stage frames, lights and grounds the model with no setup. Tapping a
/// part opens it, hovering one outlines it, and each [SceneAnchor] label
/// follows its part and hides when the car is in the way. Dragging from
/// anywhere turns the camera, since only a tap is a tap.
class ExampleStage extends StatefulWidget {
  const ExampleStage({super.key});

  @override
  State<ExampleStage> createState() => _ExampleStageState();
}

/// A part of the car that swings open.
class _Part {
  _Part(this.nodeName, this.label, this.axis, this.anchor);

  final String nodeName;
  final String label;
  final vm.Vector3 axis;

  /// Where its label sits, in the part's own space.
  final vm.Vector3 anchor;

  late final Node node;
  late final vm.Matrix4 closed;
  bool open = false;
}

class _ExampleStageState extends State<ExampleStage> {
  static final vm.Vector4 _outline = vm.Vector4(0.2, 0.9, 1.0, 1.0);

  final OrbitCameraController _orbit = OrbitCameraController(
    azimuth: 0.6,
    polar: 0.25,
  );

  final List<_Part> _parts = [
    _Part(
      'DoorFront.L',
      'Front door',
      vm.Vector3(0, 1, 0),
      vm.Vector3(-1.0, -0.1, -0.4),
    ),
    _Part(
      'DoorFront.R',
      'Passenger door',
      vm.Vector3(0, 1, 0),
      vm.Vector3(1.0, 0.1, 0.4),
    ),
    _Part('Frunk', 'Hood', vm.Vector3(0, 0, 1), vm.Vector3(0.85, 0.05, 0)),
    _Part('Trunk', 'Trunk', vm.Vector3(0, 0, -1), vm.Vector3(-0.8, 0.05, 0)),
  ];

  EnvironmentPreset? _environment;
  StageBackdrop _backdrop = StageBackdrop.blurred;
  bool _formers = true;
  bool _loaded = false;

  void _onLoaded(Node model) {
    for (final part in _parts) {
      final node = part.node = model.getChildByName(part.nodeName)!;
      part.closed = node.localTransform.clone();
      // The model's own nodes take callbacks too.
      node.pointerCallbacks = ScenePointerCallbacks(
        cursor: SystemMouseCursors.click,
        onHover: (hovering) => _highlight(node, hovering ? _outline : null),
        onTap: (event) {
          event.stopPropagation();
          _toggle(part);
        },
      );
    }
    setState(() => _loaded = true);
  }

  void _toggle(_Part part) => setState(() {
    part.open = !part.open;
    part.node.localTransform = part.closed.clone()
      ..rotate(part.axis, part.open ? math.pi / 3 : 0);
  });

  // An outline does not inherit, so it is set on the whole part.
  void _highlight(Node node, vm.Vector4? color) {
    node.highlightColor = color;
    for (final child in node.children) {
      _highlight(child, color);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: CameraControls(
            controller: _orbit,
            child: SceneView.declarative(
              children: [
                Stage(
                  controller: _orbit,
                  environment: _environment,
                  backdrop: _backdrop,
                  lightFormers: [
                    if (_formers) ...[
                      LightFormer(
                        position: vm.Vector3(-3, 2.5, 2),
                        height: 3,
                        intensity: 8,
                      ),
                      LightFormer(
                        shape: LightFormerShape.ring,
                        position: vm.Vector3(3, 2, 2),
                        width: 1.5,
                        height: 1.5,
                        color: vm.Vector3(0.5, 0.7, 1.0),
                        intensity: 8,
                      ),
                    ],
                  ],
                  children: [
                    SceneModel('assets_src/fcar.glb', onLoaded: _onLoaded),
                  ],
                ),
                if (_loaded)
                  for (final part in _parts)
                    SceneSubtree(
                      parent: part.node,
                      children: [
                        SceneAnchor(
                          offset: part.anchor,
                          occlude: true,
                          child: _Label(
                            part.open ? 'Close' : part.label,
                            onTap: () => _toggle(part),
                          ),
                        ),
                      ],
                    ),
              ],
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 16,
          child: Center(child: _buildControls()),
        ),
      ],
    );
  }

  Widget _buildControls() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Wrap(
          spacing: 16,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownButton<EnvironmentPreset?>(
              value: _environment,
              onChanged: (value) => setState(() => _environment = value),
              items: [
                const DropdownMenuItem(child: Text('built-in studio')),
                for (final preset in EnvironmentPreset.values)
                  DropdownMenuItem(value: preset, child: Text(preset.name)),
              ],
            ),
            SegmentedButton<StageBackdrop>(
              selected: {_backdrop},
              onSelectionChanged: (selection) =>
                  setState(() => _backdrop = selection.first),
              segments: [
                for (final backdrop in StageBackdrop.values)
                  ButtonSegment(value: backdrop, label: Text(backdrop.name)),
              ],
            ),
            FilterChip(
              label: const Text('Light formers'),
              selected: _formers,
              onSelected: (value) => setState(() => _formers = value),
            ),
          ],
        ),
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text, {required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xCC101820),
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Text(
            text,
            style: const TextStyle(color: Colors.white, fontSize: 13),
          ),
        ),
      ),
    );
  }
}

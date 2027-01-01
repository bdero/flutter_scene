// Extended range output on the web. With the WebGPU backend and a display
// that has the range, the glowing bars come out brighter than the white page
// around the view, each one a stop above the last. Everywhere else the scene
// draws in standard range and the page says why.

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart' hide Material;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';

class ExampleHdrOutput extends StatefulWidget {
  const ExampleHdrOutput({super.key});

  @override
  State<ExampleHdrOutput> createState() => _ExampleHdrOutputState();
}

class _ExampleHdrOutputState extends State<ExampleHdrOutput> {
  final Scene scene = Scene();
  bool _enabled = true;
  double _headroom = 4.0;

  @override
  void initState() {
    super.initState();
    // Five bars, doubling in brightness from display white.
    for (var i = 0; i < 5; i++) {
      final level = (1 << i).toDouble();
      final material = PhysicallyBasedMaterial()
        ..baseColorFactor = vm.Vector4(0, 0, 0, 1)
        ..emissiveFactor = vm.Vector4(level, level * 0.9, level * 0.75, 1)
        ..vertexColorWeight = 0.0;
      scene.add(
        Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.6, 2.2, 0.2)), material))
          ..localTransform = vm.Matrix4.translation(
            vm.Vector3((i - 2) * 0.9, 1.2, 0),
          ),
      );
    }
    final floor = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.5, 0.5, 0.5, 1)
      ..roughnessFactor = 0.4
      ..vertexColorWeight = 0.0;
    scene.add(Node(mesh: Mesh(PlaneGeometry(width: 12, depth: 12), floor)));
    _apply();
  }

  void _apply() {
    scene.hdrOutput
      ..enabled = _enabled
      ..headroom = _headroom;
  }

  String get _status {
    if (!kIsWeb) {
      return 'Native output stays in standard range until Flutter offers an '
          'extended range surface.';
    }
    if (!HdrOutputSettings.isSupported) {
      return 'This build draws with WebGL2. Build with '
          '--dart-define=flutter_scene.webgpu=true for extended range.';
    }
    if (!HdrOutputSettings.displayHasExtendedRange) {
      return 'This display reports standard range, so nothing can go past '
          'white.';
    }
    return 'Extended range is available on this display.';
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
            // Extended range needs the frame on a canvas of the page.
            webPresentation: ScenePresentation.domCanvas,
            camera: PerspectiveCamera(
              position: vm.Vector3(0, 1.6, 6),
              target: vm.Vector3(0, 1.1, 0),
            ),
            onTick: (elapsed, deltaSeconds) => exampleSettings.applyTo(scene),
          ),
        ),
        ExampleOverlay.bottomLeftPanel(
          child: ExamplePanelCard(
            icon: Icons.hdr_on_outlined,
            title: 'HDR output',
            maxBodyHeight: 260,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_status, style: const TextStyle(color: Colors.white70)),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Extended range',
                    style: TextStyle(color: Colors.white),
                  ),
                  value: _enabled,
                  onChanged: (v) => setState(() {
                    _enabled = v;
                    _apply();
                  }),
                ),
                Row(
                  children: [
                    const SizedBox(
                      width: 110,
                      child: Text(
                        'Headroom',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    Expanded(
                      child: Slider(
                        value: _headroom,
                        min: 1,
                        max: 8,
                        onChanged: (v) => setState(() {
                          _headroom = v;
                          _apply();
                        }),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

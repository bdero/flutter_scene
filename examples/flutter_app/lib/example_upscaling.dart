// A low render scale brought back up to the display's resolution. The
// display stretch is what a low scale gets by default; the spatial filter
// reconstructs edges and sharpens in a pass of its own. The panel shows the
// frame time, so the cost of each choice reads off directly.

import 'dart:math' as math;

import 'package:flutter/material.dart' hide Material;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';

class ExampleUpscaling extends StatefulWidget {
  const ExampleUpscaling({super.key});

  @override
  State<ExampleUpscaling> createState() => _ExampleUpscalingState();
}

class _ExampleUpscalingState extends State<ExampleUpscaling> {
  final Scene scene = Scene();
  final Node _group = Node();
  bool loaded = false;
  Object? _loadError;

  double _scale = 0.5;
  bool _spatial = true;
  double _frameMs = 0;
  int _frames = 0;
  double _windowSeconds = 0;

  @override
  void initState() {
    super.initState();
    _applyScale();
    _load();
  }

  void _applyScale() {
    scene.renderScale = _scale;
    scene.renderQuality
      ..upscaling = _spatial ? UpscaleFilter.spatial : UpscaleFilter.display
      ..upscaleSharpness = 0.5;
  }

  Future<void> _load() async {
    try {
      final dash = await loadScene('assets_src/dash.glb');
      if (!mounted) return;
      dash.createAnimationClip(dash.findAnimationByName('Walk')!)
        ..loop = true
        ..play();
      _group.add(dash);
      scene.add(_group);
      // Thin bars, whose edges show what each filter does to fine detail.
      final bar = PhysicallyBasedMaterial()
        ..baseColorFactor = vm.Vector4(0.9, 0.9, 0.85, 1)
        ..roughnessFactor = 0.5
        ..vertexColorWeight = 0.0;
      for (var i = 0; i < 12; i++) {
        final angle = i / 12 * math.pi * 2;
        scene.add(
          Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.05, 3, 0.05)), bar))
            ..localTransform =
                vm.Matrix4.translation(
                  vm.Vector3(math.cos(angle) * 2.6, 1.5, math.sin(angle) * 2.6),
                ) *
                vm.Matrix4.rotationZ(0.25),
        );
      }
      scene.add(
        Node()..addComponent(
          DirectionalLightComponent.aimed(
            DirectionalLight(intensity: 3.0, castsShadow: true),
            vm.Vector3(-0.5, -0.8, -0.6),
          ),
        ),
      );
      setState(() => loaded = true);
    } catch (error, stackTrace) {
      debugPrint('Upscaling could not load: $error\n$stackTrace');
      if (mounted) setState(() => _loadError = error);
    }
  }

  void _measure(double deltaSeconds) {
    _windowSeconds += deltaSeconds;
    if (++_frames < 60) return;
    final ms = _windowSeconds / _frames * 1000;
    debugPrint(
      'upscaling: scale=${_scale.toStringAsFixed(2)} '
      'filter=${_spatial ? 'spatial' : 'display'} '
      'frame=${ms.toStringAsFixed(2)} ms',
    );
    _frames = 0;
    _windowSeconds = 0;
    if (mounted) setState(() => _frameMs = ms);
  }

  @override
  void dispose() {
    scene.removeAll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loadError = _loadError;
    if (loadError != null) {
      return ExampleLoadFailureCard(
        title: 'Upscaling could not load',
        detail: '$loadError',
      );
    }
    if (!loaded) {
      return const Center(child: CircularProgressIndicator());
    }
    return Stack(
      children: [
        Positioned.fill(
          child: SceneView(
            scene,
            camera: PerspectiveCamera(
              position: vm.Vector3(0, 2.2, 6),
              target: vm.Vector3(0, 1.4, 0),
            ),
            onTick: (elapsed, deltaSeconds) {
              _group.localTransform = vm.Matrix4.rotationY(
                elapsed.inMicroseconds / 1e6 * 0.4,
              );
              _group.markBoundsDirty();
              _measure(deltaSeconds);
              exampleSettings.applyTo(scene);
            },
          ),
        ),
        ExampleOverlay.bottomLeftPanel(
          child: ExamplePanelCard(
            icon: Icons.photo_size_select_large_outlined,
            title: 'Upscaling',
            maxBodyHeight: 280,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    for (final scale in const [0.5, 0.67, 0.85, 1.0])
                      ChoiceChip(
                        label: Text('${(scale * 100).round()}%'),
                        selected: _scale == scale,
                        onSelected: (_) => setState(() {
                          _scale = scale;
                          _applyScale();
                        }),
                      ),
                  ],
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Spatial upscaling',
                    style: TextStyle(color: Colors.white),
                  ),
                  value: _spatial,
                  onChanged: (v) => setState(() {
                    _spatial = v;
                    _applyScale();
                  }),
                ),
                Text(
                  'Frame ${_frameMs.toStringAsFixed(1)} ms',
                  style: const TextStyle(color: Colors.white70),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

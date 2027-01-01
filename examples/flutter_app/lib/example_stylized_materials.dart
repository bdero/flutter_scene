// The stylized built-in materials on one model, which are cel shading by
// bands or by a ramp texture with an ink outline, a material capture, and the
// normal and depth debug looks. None of them needs a shader of the app's own.
// Each is a class to construct, and its shaders load the first time one is
// used.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Material;
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';

enum _Look { toon, toonRamp, matcap, normals, depth }

class ExampleStylizedMaterials extends StatefulWidget {
  const ExampleStylizedMaterials({super.key});

  @override
  State<ExampleStylizedMaterials> createState() =>
      _ExampleStylizedMaterialsState();
}

class _ExampleStylizedMaterialsState extends State<ExampleStylizedMaterials> {
  final Scene scene = Scene();
  final Node _dashGroup = Node();
  bool loaded = false;
  Object? _loadError;

  _Look _look = _Look.toon;
  bool _outline = true;
  double _bands = 3;
  double _rim = 0.7;
  double _outlineWidth = 0.004;

  late final ToonMaterial _toon = ToonMaterial(
    baseColor: const Rgba(0.32, 0.6, 0.95),
    specularColor: Rgba.white,
    rimColor: const Rgba(0.6, 0.85, 1.0),
    rimStrength: _rim,
  );
  late final ToonMaterial _toonRamp = ToonMaterial(
    baseColor: const Rgba(0.95, 0.9, 0.8),
  );
  late final ToonOutlineMaterial _outlineMaterial = ToonOutlineMaterial(
    color: const Rgba(0.05, 0.05, 0.12),
    width: _outlineWidth,
  );
  late final MatcapMaterial _matcap = MatcapMaterial();
  late final NormalDebugMaterial _normals = NormalDebugMaterial();
  late final DepthDebugMaterial _depth = DepthDebugMaterial(near: 4, far: 8);

  // The model's surface geometry, one entry per primitive it loaded with.
  final List<(Mesh, Geometry)> _surfaces = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final dash = await loadScene('assets_src/dash.glb');
      _toonRamp.rampTexture = await _rampTexture();
      _matcap.texture = await _matcapTexture();
      if (!mounted) return;
      dash.createAnimationClip(dash.findAnimationByName('Walk')!)
        ..loop = true
        ..play();
      _collectSurfaces(dash);
      _dashGroup.add(dash);
      scene.add(_dashGroup);
      // The toon materials take their light from the scene, shadows included.
      scene.add(
        Node()..addComponent(
          DirectionalLightComponent.aimed(
            DirectionalLight(intensity: 3.0, castsShadow: true),
            vm.Vector3(-0.5, -0.8, -0.6),
          ),
        ),
      );
      _applyLook();
      setState(() => loaded = true);
    } catch (error, stackTrace) {
      debugPrint('Stylized materials could not load: $error\n$stackTrace');
      if (mounted) setState(() => _loadError = error);
    }
  }

  void _collectSurfaces(Node node) {
    final mesh = node.mesh;
    if (mesh != null) {
      for (final primitive in mesh.primitives) {
        _surfaces.add((mesh, primitive.geometry));
      }
    }
    node.children.forEach(_collectSurfaces);
  }

  Material get _surfaceMaterial => switch (_look) {
    _Look.toon => _toon,
    _Look.toonRamp => _toonRamp,
    _Look.matcap => _matcap,
    _Look.normals => _normals,
    _Look.depth => _depth,
  };

  bool get _looksToon => _look == _Look.toon || _look == _Look.toonRamp;

  // Rebuilds each mesh as its surface, plus the outline hull over the same
  // geometry while a toon look wants one.
  void _applyLook() {
    final surface = _surfaceMaterial;
    final meshes = <Mesh>{for (final (mesh, _) in _surfaces) mesh};
    for (final mesh in meshes) {
      mesh.primitives.clear();
    }
    for (final (mesh, geometry) in _surfaces) {
      mesh.primitives.add(MeshPrimitive(geometry, surface));
      if (_looksToon && _outline) {
        mesh.primitives.add(MeshPrimitive(geometry, _outlineMaterial));
      }
    }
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
        title: 'Stylized materials could not load',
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
              position: vm.Vector3(0, 2, 6),
              target: vm.Vector3(0, 1.5, 0),
            ),
            onTick: (elapsed, deltaSeconds) {
              _dashGroup.localTransform = vm.Matrix4.rotationY(
                elapsed.inMicroseconds / 1e6 * 0.5,
              );
              _dashGroup.markBoundsDirty();
              exampleSettings.applyTo(scene);
            },
          ),
        ),
        ExampleOverlay.bottomLeftPanel(
          child: ExamplePanelCard(
            icon: Icons.brush_outlined,
            title: 'Stylized materials',
            maxBodyHeight: 300,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final look in _Look.values)
                      ChoiceChip(
                        label: Text(_lookLabels[look]!),
                        selected: _look == look,
                        onSelected: (_) => setState(() {
                          _look = look;
                          _applyLook();
                        }),
                      ),
                  ],
                ),
                if (_look == _Look.toon) ...[
                  _Slider(
                    label: 'Bands',
                    value: _bands,
                    min: 2,
                    max: 6,
                    onChanged: (v) => setState(() {
                      _bands = v.roundToDouble();
                      _toon.bandCount = _bands.toInt();
                    }),
                  ),
                  _Slider(
                    label: 'Rim light',
                    value: _rim,
                    min: 0,
                    max: 2,
                    onChanged: (v) => setState(() {
                      _rim = v;
                      _toon.rimStrength = v;
                    }),
                  ),
                ],
                if (_looksToon) ...[
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Outline',
                      style: TextStyle(color: Colors.white),
                    ),
                    value: _outline,
                    onChanged: (v) => setState(() {
                      _outline = v;
                      _applyLook();
                    }),
                  ),
                  if (_outline)
                    _Slider(
                      label: 'Outline width',
                      value: _outlineWidth * 1000,
                      min: 1,
                      max: 12,
                      onChanged: (v) => setState(() {
                        _outlineWidth = v / 1000;
                        _outlineMaterial.width = _outlineWidth;
                      }),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

const _lookLabels = {
  _Look.toon: 'Toon',
  _Look.toonRamp: 'Toon ramp',
  _Look.matcap: 'Matcap',
  _Look.normals: 'Normals',
  _Look.depth: 'Depth',
};

Future<gpu.Texture> _texture(
  int width,
  int height,
  List<int> Function(int x, int y) color,
) async {
  final pixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final rgb = color(x, y);
      final o = (y * width + x) * 4;
      pixels
        ..[o] = rgb[0]
        ..[o + 1] = rgb[1]
        ..[o + 2] = rgb[2]
        ..[o + 3] = 255;
    }
  }
  final decoded = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    width,
    height,
    ui.PixelFormat.rgba8888,
    decoded.complete,
  );
  return gpuTextureFromImage(await decoded.future);
}

// A three tone ramp whose shadow tone leans violet.
Future<gpu.Texture> _rampTexture() => _texture(64, 1, (x, _) {
  if (x < 28) return const [86, 70, 140];
  if (x < 44) return const [200, 160, 175];
  return const [255, 250, 235];
});

// A material capture drawn in code, a glossy copper ball under a key light
// from the upper left and a cool fill from below.
Future<gpu.Texture> _matcapTexture() => _texture(128, 128, (x, y) {
  final u = (x + 0.5) / 64 - 1;
  final v = 1 - (y + 0.5) / 64;
  final r2 = u * u + v * v;
  if (r2 > 1) return const [12, 10, 10];
  final z = math.sqrt(1 - r2);
  final key = (u * -0.5 + v * 0.6 + z * 0.62).clamp(0.0, 1.0);
  final fill = (v * -0.8 + z * 0.3).clamp(0.0, 1.0) * 0.35;
  final highlight = math.pow(
    (u * -0.35 + v * 0.45 + z * 0.82).clamp(0.0, 1.0),
    48,
  );
  int channel(double base, double cool) =>
      ((base * (0.08 + 0.92 * key) + cool * fill + highlight) * 255)
          .clamp(0, 255)
          .round();
  return [channel(0.95, 0.2), channel(0.5, 0.4), channel(0.25, 0.9)];
});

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

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Material;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_settings.dart';

/// A short-fur swatch built from tapered ribbons and a custom material.
class ExampleFurStrands extends StatefulWidget {
  const ExampleFurStrands({super.key});

  @override
  State<ExampleFurStrands> createState() => _ExampleFurStrandsState();
}

class _ExampleFurStrandsState extends State<ExampleFurStrands> {
  final Scene _scene = Scene();
  final PerspectiveCamera _camera = PerspectiveCamera(
    position: vm.Vector3(0, 0.24, 3.4),
  );
  Node? _fur;
  Object? _loadError;
  bool _orbit = true;
  double _angle = 0.25;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final material = await loadFmatMaterial('assets/fur_strands.fmat');
      if (!mounted) return;
      final base = PhysicallyBasedMaterial()
        ..baseColorFactor = vm.Vector4(0.36, 0.21, 0.13, 1)
        ..roughnessFactor = 0.94;
      final substrate = Node(mesh: Mesh(SphereGeometry(radius: 0.89), base));
      final fur = Node(mesh: Mesh(_buildFur(), material))
        ..shadowCastingMode = ShadowCastingMode.off;
      _scene.add(substrate..add(fur));
      setState(() => _fur = fur);
    } catch (error, stack) {
      debugPrint('Could not load Fur Strands: $error\n$stack');
      if (mounted) setState(() => _loadError = error);
    }
  }

  @override
  void dispose() {
    _scene.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fur = _fur;
    if (fur == null) {
      return Center(
        child: _loadError == null
            ? const CircularProgressIndicator()
            : const Text('Could not load Fur Strands.'),
      );
    }
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Stack(
      children: [
        Positioned.fill(
          child: SceneView(
            _scene,
            camera: _camera,
            onTick: (_, dt) {
              if (_orbit && !reduceMotion) {
                _angle = (_angle + dt * 0.36) % (2 * math.pi);
              }
              _camera.position = vm.Vector3(
                math.sin(_angle) * 3.4,
                0.24,
                math.cos(_angle) * 3.4,
              );
              exampleSettings.applyTo(_scene);
            },
          ),
        ),
        ExampleOverlay.bottomLeft(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilterChip(
                label: const Text('Fur'),
                selected: fur.visible,
                onSelected: (value) => setState(() => fur.visible = value),
              ),
              FilterChip(
                label: const Text('Orbit'),
                selected: _orbit && !reduceMotion,
                onSelected: reduceMotion
                    ? null
                    : (value) => setState(() => _orbit = value),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

MeshGeometry _buildFur() {
  const strandCount = 18000;
  const segments = 4;
  const verticesPerStrand = 2 * (segments + 1);
  const goldenAngle = math.pi * (3 - 2.23606797749979);
  final random = math.Random(14);
  final positions = Float32List(strandCount * verticesPerStrand * 3);
  final normals = Float32List(positions.length);
  final uv = Float32List(strandCount * verticesPerStrand * 2);
  final colors = Float32List(strandCount * verticesPerStrand * 4);
  final indices = Uint32List(strandCount * segments * 6);
  final combAxis = vm.Vector3(0.2, -1.0, 0.38)..normalize();
  var vertex = 0;
  var index = 0;

  for (var strand = 0; strand < strandCount; strand++) {
    // A jittered Fibonacci sphere distributes roots evenly without rows.
    final y = 1 - 2 * (strand + random.nextDouble()) / strandCount;
    final azimuth = strand * goldenAngle;
    final radius = math.sqrt(1 - y * y);
    final normal = vm.Vector3(
      radius * math.cos(azimuth),
      y,
      radius * math.sin(azimuth),
    );
    final around = vm.Vector3(-math.sin(azimuth), 0, math.cos(azimuth));
    final along = normal.cross(around);
    normal
      ..addScaled(around, (random.nextDouble() - 0.5) * 0.049)
      ..addScaled(along, (random.nextDouble() - 0.5) * 0.049)
      ..normalize();
    final comb = combAxis - normal * normal.dot(combAxis);
    final across = normal.cross(comb)..normalize();
    final drift = across * ((random.nextDouble() - 0.5) * 0.78);
    final lean = comb * (0.7 + 0.6 * random.nextDouble()) + drift;
    final lengthSample = random.nextDouble();
    final length = 0.065 + 0.12 * lengthSample * lengthSample;
    final halfWidth = 0.002 + 0.0015 * random.nextDouble();
    final tint = 0.74 + 0.32 * random.nextDouble();
    final base = vertex;

    for (var step = 0; step <= segments; step++) {
      final t = step / segments;
      final center =
          normal * (0.887 + length * t * (1 - 0.48 * t)) +
          lean * (length * t * t);
      final edge = across * (halfWidth * (1 - 0.86 * t));
      for (var side = 0; side < 2; side++) {
        final point = side == 0 ? center - edge : center + edge;
        point.copyIntoArray(positions, vertex * 3);
        normal.copyIntoArray(normals, vertex * 3);
        uv[vertex * 2] = side.toDouble();
        uv[vertex * 2 + 1] = t;
        colors[vertex * 4] = 0.72 * tint;
        colors[vertex * 4 + 1] = 0.47 * tint;
        colors[vertex * 4 + 2] = 0.29 * tint;
        colors[vertex * 4 + 3] = 1;
        vertex++;
      }
      if (step == segments) continue;
      final left = base + step * 2;
      indices[index++] = left;
      indices[index++] = left + 1;
      indices[index++] = left + 2;
      indices[index++] = left + 1;
      indices[index++] = left + 3;
      indices[index++] = left + 2;
    }
  }

  return MeshGeometry.fromArrays(
    positions: positions,
    normals: normals,
    texCoords: uv,
    colors: colors,
    indices: indices,
  );
}

import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart' hide Material;
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_settings.dart';
import 'fur_strands_geometry.dart';

/// Renders the short-fur swatch converted from a Blender Alembic export.
class ExampleFurStrands extends StatefulWidget {
  const ExampleFurStrands({super.key});

  @override
  State<ExampleFurStrands> createState() => _ExampleFurStrandsState();
}

class _ExampleFurStrandsState extends State<ExampleFurStrands> {
  static const _eyeX = 1.75;
  static const _eyeY = 0.62;
  static const _eyeZ = 5.1;
  static const _viewHeight = 2.45;
  static final _initialAngle = math.atan2(_eyeX, _eyeZ);
  static final _orbitRadius = math.sqrt(_eyeX * _eyeX + _eyeZ * _eyeZ);

  final Scene _scene = Scene();
  final OrthographicCamera _camera = OrthographicCamera(
    position: vm.Vector3(_eyeX, _eyeY, _eyeZ),
    projection: OrthographicProjection(
      size: const OrthographicSize.height(_viewHeight),
    ),
  );

  PreprocessedMaterial? _material;
  Node? _fur;
  Object? _loadError;
  bool _orbit = true;
  bool _subpixelCoverage = false;
  bool _coatLighting = true;
  double _angle = _initialAngle;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final material = await loadFmatMaterial('assets/fur_strands.fmat');
      final substrate = await loadFmatMaterial(
        'assets/fur_strands/substrate.fmat',
      );
      final packed = await rootBundle.load(
        'assets/fur_strands/silver-down.strands.gz',
      );
      final environment = await EnvironmentMap.fromEquirectImageAsset(
        assetPath: 'assets/fur_strands/studio.exr',
      );
      if (!mounted) return;

      final asset = const GZipDecoder().decodeBytes(
        packed.buffer.asUint8List(packed.offsetInBytes, packed.lengthInBytes),
        verify: true,
      );
      _scene.environment = environment;
      exampleSettings.applyTo(_scene);
      _material = material;
      material.parameters.setFloat('coat_lighting', 1);
      _updateView();
      final fur = Node(
        mesh: Mesh(strandGeometry(ByteData.sublistView(asset)), material),
      )..shadowCastingMode = ShadowCastingMode.off;
      _scene
        ..add(
          Node(
            mesh: Mesh(
              SphereGeometry(radius: 0.9, segments: 112, rings: 80),
              substrate,
            ),
          ),
        )
        ..add(fur);
      setState(() => _fur = fur);
    } catch (error, stack) {
      debugPrint('Could not load Fur Strands: $error\n$stack');
      if (mounted) setState(() => _loadError = error);
    }
  }

  void _updateView() {
    _camera.position = vm.Vector3(
      math.sin(_angle) * _orbitRadius,
      _eyeY,
      math.cos(_angle) * _orbitRadius,
    );
    _material?.parameters.setVec3('view_axis', _camera.position.normalized());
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
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    return Stack(
      children: [
        Positioned.fill(
          child: LayoutBuilder(
            builder: (_, constraints) => SceneView(
              _scene,
              camera: _camera,
              pixelRatio: pixelRatio,
              onTick: (_, dt) {
                if (_orbit && !reduceMotion) {
                  _angle = (_angle + dt * 0.36) % (2 * math.pi);
                  _updateView();
                }
                exampleSettings.applyTo(_scene);
                final targetHeight =
                    constraints.maxHeight *
                    pixelRatio *
                    exampleSettings.renderScale;
                _material?.parameters.setFloat(
                  'minimum_width',
                  _subpixelCoverage
                      ? _viewHeight / math.max(1.0, targetHeight)
                      : 0,
                );
              },
            ),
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
              FilterChip(
                label: const Text('Subpixel coverage'),
                selected: _subpixelCoverage,
                onSelected: (value) =>
                    setState(() => _subpixelCoverage = value),
              ),
              FilterChip(
                label: const Text('Coat lighting'),
                selected: _coatLighting,
                onSelected: (value) => setState(() {
                  _coatLighting = value;
                  _material?.parameters.setFloat(
                    'coat_lighting',
                    value ? 1 : 0,
                  );
                }),
              ),
              ActionChip(
                label: const Text('Comparison view'),
                onPressed: () => setState(() {
                  _orbit = false;
                  _angle = _initialAngle;
                  _updateView();
                }),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

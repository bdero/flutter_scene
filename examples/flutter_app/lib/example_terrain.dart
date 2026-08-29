import 'dart:math' as math;

import 'package:flutter/material.dart' hide Material;
import 'package:flutter/services.dart';
import 'package:flutter_scene/noise.dart';
import 'package:flutter_scene/physics.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_rapier/flutter_scene_rapier.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';
import 'quake_camera.dart';

/// A four-region sculptable terrain: noise-generated hills split by the
/// autoshader into grass and rock, automatic foliage growing from the
/// painted layers, per-region heightfield colliders (spawn balls to watch
/// them roll the slopes), a painted hole, and live brush editing. Fly with
/// WASD/QE and drag to look; arm a brush mode to sculpt with the pointer.
class ExampleTerrain extends StatefulWidget {
  const ExampleTerrain({super.key});

  @override
  State<ExampleTerrain> createState() => _ExampleTerrainState();
}

/// The pointer's job while dragging.
enum _DragMode { look, raise, dig, smooth, flatten, paint, hole }

class _ExampleTerrainState extends State<ExampleTerrain> {
  final Scene scene = Scene();
  final QuakeCamera _quakeCamera = QuakeCamera(
    position: vm.Vector3(0, 22, 42),
    pitch: -0.45,
  )..speed = 16.0;
  final FocusNode _sceneFocus = FocusNode(debugLabel: 'terrain-scene');

  late final TerrainComponent _terrain;
  late final PhysicsWorld _world;
  _DragMode _dragMode = _DragMode.look;
  double _brushRadius = 6.0;
  double _brushStrength = 6.0;
  int _balls = 0;
  Size _viewSize = Size.zero;

  static final _ballColors = <vm.Vector4>[
    vm.Vector4(0.90, 0.25, 0.25, 1),
    vm.Vector4(0.25, 0.55, 0.95, 1),
    vm.Vector4(0.95, 0.75, 0.20, 1),
    vm.Vector4(0.60, 0.30, 0.85, 1),
  ];

  @override
  void initState() {
    super.initState();

    scene.directionalLight = DirectionalLight(
      direction: vm.Vector3(-0.55, -1.0, -0.4),
      intensity: 3.2,
      castsShadow: true,
      shadowMaxDistance: 90.0,
    );

    _world = PhysicsWorld(RapierWorld(gravity: vm.Vector3(0, -9.81, 0)));
    scene.root.addComponent(_world);

    _terrain = TerrainComponent(
      data: TerrainData(regionSize: 64, resolution: 129),
      palette: TerrainPalette(
        layers: [
          TerrainLayer(
            name: 'Grass',
            color: vm.Vector4(0.33, 0.47, 0.22, 1),
            roughness: 0.95,
          ),
          TerrainLayer(
            name: 'Rock',
            color: vm.Vector4(0.45, 0.43, 0.40, 1),
            roughness: 0.9,
          ),
          TerrainLayer(
            name: 'Dirt',
            color: vm.Vector4(0.42, 0.31, 0.20, 1),
            roughness: 1.0,
          ),
          TerrainLayer(
            name: 'Snow',
            color: vm.Vector4(0.92, 0.94, 0.97, 1),
            roughness: 0.6,
          ),
        ],
        autoshader: TerrainAutoshader(
          slopeStartDegrees: 28,
          slopeEndDegrees: 50,
        ),
      ),
    );

    final data = _terrain.data;
    for (var z = -1; z <= 0; z++) {
      for (var x = -1; x <= 0; x++) {
        data.addRegion(TerrainRegionCoord(x, z));
      }
    }

    // Rolling fractal hills. CPU noise matches the GPU library on native;
    // spans both regions seamlessly because heights live on one global
    // sample grid.
    final noise = FastNoiseLite(seed: 20260829)
      ..frequency = 0.014
      ..fractalType = FractalType.fbm
      ..octaves = 4;
    final span = data.resolution - 1;
    final spacing = data.sampleSpacing;
    for (var gz = -span; gz <= span; gz++) {
      for (var gx = -span; gx <= span; gx++) {
        final x = gx * spacing;
        final z = gz * spacing;
        final rolling = noise.getNoise2(x, z) * 7.0;
        // A broad dome keeps the middle interesting and the rim low.
        final dome = 4.0 * math.exp(-(x * x + z * z) / (45.0 * 45.0));
        data.setHeightSample(gx, gz, rolling + dome);
      }
    }

    // A flattened spawn shelf, a dirt path painted across it, and a hole.
    sculptTerrain(
      data,
      brush: const TerrainBrush(
        kind: TerrainBrushKind.flatten,
        radius: 10,
        strength: 1,
        targetHeight: 2.0,
      ),
      x: 0,
      z: 24,
    );
    for (var i = 0; i < 10; i++) {
      paintTerrainLayer(
        data,
        brush: const TerrainBrush(radius: 2.5, strength: 1, falloff: 0.6),
        layer: 2,
        x: 0,
        z: 24.0 - i * 4.5,
      );
    }
    paintTerrainHole(
      data,
      brush: const TerrainBrush(radius: 2, falloff: 1),
      hole: true,
      x: 14,
      z: 22,
    );

    // Automatic foliage: grass tufts on the grass layer, boulders on rock.
    _terrain.foliage.addAll([
      TerrainFoliageRecipe(
        geometry: CuboidGeometry(vm.Vector3(0.10, 0.55, 0.10)),
        material: PhysicallyBasedMaterial()
          ..baseColorFactor = vm.Vector4(0.30, 0.52, 0.20, 1)
          ..roughnessFactor = 1.0
          ..vertexColorWeight = 0.0,
        layer: 0,
        density: 0.35,
        maxSlopeDegrees: 32,
        cullDistance: 55,
      ),
      TerrainFoliageRecipe(
        geometry: IcosphereGeometry(radius: 0.5, subdivisions: 0),
        material: PhysicallyBasedMaterial()
          ..baseColorFactor = vm.Vector4(0.40, 0.39, 0.37, 1)
          ..roughnessFactor = 0.9
          ..vertexColorWeight = 0.0,
        layer: 1,
        density: 0.02,
        maxSlopeDegrees: 60,
        minScale: 0.5,
        maxScale: 1.6,
        cullDistance: 70,
        seed: 7,
      ),
    ]);

    scene.add(Node(name: 'terrain')..addComponent(_terrain));
    _spawnBalls(8);
  }

  @override
  void dispose() {
    _sceneFocus.dispose();
    super.dispose();
  }

  void _spawnBalls(int count) {
    final random = math.Random(_balls);
    for (var i = 0; i < count; i++) {
      final color = _ballColors[(_balls + i) % _ballColors.length];
      final x = (random.nextDouble() - 0.5) * 40;
      final z = (random.nextDouble() - 0.5) * 40;
      final node = Node(
        name: 'ball',
        localTransform: vm.Matrix4.translation(vm.Vector3(x, 22, z)),
        mesh: Mesh(
          IcosphereGeometry(radius: 0.6, subdivisions: 2),
          PhysicallyBasedMaterial()
            ..baseColorFactor = color
            ..roughnessFactor = 0.35
            ..vertexColorWeight = 0.0,
        ),
      );
      node.addComponent(RigidBody(type: BodyType.dynamic_, mass: 2));
      node.addComponent(
        Collider(
          shape: SphereShape(radius: 0.6),
          material: const PhysicsMaterial(friction: 0.7, restitution: 0.35),
        ),
      );
      scene.add(node);
    }
    setState(() => _balls += count);
  }

  void _sculptAt(Offset position) {
    if (_viewSize == Size.zero) return;
    final ray = _quakeCamera.camera.screenPointToRay(
      position.toVector2(),
      _viewSize.toSize2D(),
    );
    final hit = _terrain.raycast(ray.origin, ray.direction, maxDistance: 400);
    if (hit == null) return;
    final point = hit.position;
    final data = _terrain.data;
    switch (_dragMode) {
      case _DragMode.look:
        return;
      case _DragMode.raise:
      case _DragMode.dig:
        sculptTerrain(
          data,
          brush: TerrainBrush(
            radius: _brushRadius,
            strength: _dragMode == _DragMode.dig
                ? -_brushStrength
                : _brushStrength,
          ),
          x: point.x,
          z: point.z,
          deltaSeconds: 1 / 60.0,
        );
      case _DragMode.smooth:
        sculptTerrain(
          data,
          brush: TerrainBrush(
            kind: TerrainBrushKind.smooth,
            radius: _brushRadius,
            strength: _brushStrength,
          ),
          x: point.x,
          z: point.z,
          deltaSeconds: 1 / 60.0,
        );
      case _DragMode.flatten:
        sculptTerrain(
          data,
          brush: TerrainBrush(
            kind: TerrainBrushKind.flatten,
            radius: _brushRadius,
            strength: 3,
            targetHeight: point.y,
          ),
          x: point.x,
          z: point.z,
          deltaSeconds: 1 / 60.0,
        );
      case _DragMode.paint:
        paintTerrainLayer(
          data,
          brush: TerrainBrush(radius: _brushRadius, strength: 1),
          layer: 3,
          x: point.x,
          z: point.z,
          deltaSeconds: 1 / 30.0,
        );
      case _DragMode.hole:
        paintTerrainHole(
          data,
          brush: TerrainBrush(radius: _brushRadius * 0.5, falloff: 1),
          hole: !HardwareKeyboard.instance.isAltPressed,
          x: point.x,
          z: point.z,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: LayoutBuilder(
            builder: (context, constraints) {
              _viewSize = constraints.biggest;
              return Focus(
                focusNode: _sceneFocus,
                autofocus: true,
                onKeyEvent: _quakeCamera.onKeyEvent,
                child: Listener(
                  onPointerDown: (event) {
                    _sceneFocus.requestFocus();
                    if (_dragMode != _DragMode.look) {
                      _sculptAt(event.localPosition);
                    }
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanUpdate: (details) {
                      if (_dragMode == _DragMode.look) {
                        _quakeCamera.look(details.delta);
                      } else {
                        _sculptAt(details.localPosition);
                      }
                    },
                    child: SceneView(
                      scene,
                      cameraBuilder: (elapsed) {
                        _quakeCamera.move(elapsed.inMicroseconds / 1e6);
                        return _quakeCamera.camera;
                      },
                      onTick: (elapsed, deltaSeconds) =>
                          exampleSettings.applyTo(scene),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        ExampleOverlay.bottomRightPanel(paired: true, child: _controlsPanel()),
      ],
    );
  }

  Widget _controlsPanel() => ExamplePanelCard(
    icon: Icons.terrain,
    title: 'Terrain',
    width: double.infinity,
    maxBodyHeight: 340,
    body: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Fly with WASD/QE, drag to look  •  arm a brush and drag to '
          'sculpt  •  balls roll the heightfield colliders',
          style: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final (mode, label) in const [
              (_DragMode.look, 'Look'),
              (_DragMode.raise, 'Raise'),
              (_DragMode.dig, 'Dig'),
              (_DragMode.smooth, 'Smooth'),
              (_DragMode.flatten, 'Flatten'),
              (_DragMode.paint, 'Paint snow'),
              (_DragMode.hole, 'Hole'),
            ])
              ChoiceChip(
                label: Text(label, style: const TextStyle(fontSize: 11)),
                selected: _dragMode == mode,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => setState(() => _dragMode = mode),
              ),
          ],
        ),
        _slider(
          'Brush radius',
          _brushRadius,
          1,
          16,
          (value) => setState(() => _brushRadius = value),
        ),
        _slider(
          'Brush strength',
          _brushStrength,
          1,
          20,
          (value) => setState(() => _brushStrength = value),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            OutlinedButton(
              onPressed: () => _spawnBalls(8),
              child: const Text('Drop 8 balls'),
            ),
            const SizedBox(width: 8),
            Text(
              '$_balls balls',
              style: const TextStyle(color: Colors.white70),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) => Row(
    children: [
      SizedBox(
        width: 96,
        child: Text(label, style: const TextStyle(color: Colors.white70)),
      ),
      Expanded(
        child: Slider(value: value, min: min, max: max, onChanged: onChanged),
      ),
      SizedBox(
        width: 36,
        child: Text(
          value.toStringAsFixed(1),
          style: const TextStyle(color: Colors.white70),
        ),
      ),
    ],
  );
}

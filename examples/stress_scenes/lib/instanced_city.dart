import 'dart:math' as math;

import 'package:scene3d/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'column_field.dart';

/// Compare these paths with the same single-sample color and depth targets.
enum CityVisibility { packed, ids, lod, hiz, lodFirst, temporal }

CityVisibility? cityVisibility(List<String> args) {
  const prefix = '--visibility=';
  final value = args.where((arg) => arg.startsWith(prefix)).firstOrNull;
  return value == null
      ? null
      : CityVisibility.values.byName(value.substring(prefix.length));
}

/// Retained Scene version of the city flight. Each lot has a full transform,
/// tint and AABB, so the grid is smaller than the procedural shader benchmark.
class InstancedCity {
  InstancedCity({
    required this.gpuCulling,
    this.visibility,
    MeshGeometry? towerGeometry,
    int side = 512,
  }) : count = side * side {
    if (visibility != null) {
      if (!gpuCulling) {
        throw ArgumentError('Visibility modes require GPU culling');
      }
      scene.antiAliasingMode = AntiAliasingMode.none;
    }
    final towers = InstancedMesh(
      geometry: towerGeometry ?? createTowerGeometry(),
      material: PhysicallyBasedMaterial()
        ..metallicFactor = .26
        ..roughnessFactor = .42,
      cullInstances: true,
      gpuCullInstances: gpuCulling,
      compactInstanceIds: _ids,
      gpuOcclusionMode: switch (visibility) {
        CityVisibility.hiz => InstanceOcclusion.depthPrepass,
        CityVisibility.lodFirst => InstanceOcclusion.lodFirst,
        CityVisibility.temporal => InstanceOcclusion.temporal,
        _ => null,
      },
      gpuLods: [
        if (_lod) ...[
          InstanceLod(
            belowPixels: 44,
            geometry: LatheGeometry(
              [Vector2(.44, 0), Vector2(.31, 1)],
              segments: 6,
              capEnd: true,
              creaseAngle: .1,
            ),
          ),
          InstanceLod(
            belowPixels: 14,
            geometry: LatheGeometry(
              [Vector2(.39, 0), Vector2(.31, 1)],
              segments: 4,
              capEnd: true,
              creaseAngle: .1,
            ),
          ),
        ],
      ],
    );
    final random = math.Random(790);
    final transform = Matrix4.identity();
    for (var i = 0; i < count; i++) {
      final row = i ~/ side;
      final x = i % side - (side - 1) / 2 + (row & 1) * .5;
      final z = (row - (side - 1) / 2) * .8660254;
      final road = (x + .2) % 11 < 1.26 || (z + .2) % 9.52628 < 1.1;
      final seed = random.nextDouble();
      final district = .5 + .25 * math.sin(x * .22) + .25 * math.cos(z * .31);
      final levels = (4 + 51 * district * seed * seed).floor();
      transform.storage[5] = road ? .025 : levels * .19;
      transform.setTranslationRaw(x, 0, z);
      towers.addInstance(
        transform,
        color: road
            ? Vector4(.04, .065, .10, 1)
            : seed > .91
            ? Vector4(1, .52, .17, 1)
            : Vector4(.075 + .35 * seed, .22 + .45 * seed, .41 + .5 * seed, 1),
      );
    }
    scene.add(Node()..addComponent(InstancedMeshComponent(towers)));
    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(intensity: 4, castsShadow: false),
          Vector3(.65, -1, -.4),
        ),
      ),
    );
    animate(0);
  }

  static LatheGeometry createTowerGeometry() => LatheGeometry(
    [Vector2(.46, 0), Vector2(.46, .6), Vector2(.31, .6), Vector2(.31, 1)],
    segments: 6,
    capEnd: true,
    creaseAngle: .1,
  );

  final Scene scene = Scene();
  final camera = PerspectiveCamera(fovRadiansY: 1.02, fovNear: .5);
  final bool gpuCulling;
  final int count;
  final CityVisibility? visibility;

  bool get _ids => visibility != null && visibility != CityVisibility.packed;
  bool get _lod => _ids && visibility != CityVisibility.ids;

  void animate(double seconds) {
    final flight = fieldFlight(seconds, city: true);
    camera
      ..position = flight.eye
      ..target = flight.target
      ..up = flight.up
      ..fovFar = flight.far;
  }

  /// Refuse to time the CPU fallback as GPU culling.
  void checkDraw() {
    final counters = scene.renderStats.latest!.counters;
    final draws = switch (visibility) {
      CityVisibility.temporal => 6,
      CityVisibility.hiz => 4,
      CityVisibility.lod || CityVisibility.lodFirst => 3,
      _ => gpuCulling ? 1 : 0,
    };
    final split =
        visibility == CityVisibility.temporal ||
        visibility == CityVisibility.lodFirst;
    if (counters.instanceDepthSplits != (split ? 1 : 0) ||
        counters.indirectDraws != draws ||
        counters.instanceIdDraws != (_ids ? draws : 0) ||
        counters.pipelineRejected != 0) {
      throw StateError('Unexpected city draws: ${counters.toJson()}');
    }
  }
}

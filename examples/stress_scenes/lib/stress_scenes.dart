/// Synthetic scenes at renderer-hostile sizes, shared by the benchmarks that
/// run with Flutter and the ones that run without it.
library;

import 'dart:math' as math;

import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';

/// Shared per-run resources, constructed once after
/// [Scene.initializeStaticResources] completes.
class BenchResources {
  BenchResources()
    : geometry = CuboidGeometry(Vector3(1, 1, 1)),
      opaque = UnlitMaterial()..baseColorFactor = Vector4(0.8, 0.3, 0.2, 1.0),
      translucent = UnlitMaterial()
        ..baseColorFactor = Vector4(0.2, 0.5, 0.9, 0.5)
        ..alphaMode = AlphaMode.blend;

  final Geometry geometry;
  final Material opaque;
  final Material translucent;
}

/// One stress workload. The runner mounts [mount] into the scene, calls
/// [perFrame] before each measured frame, and removes [mount] afterward.
abstract class Scenario {
  Scenario(this.resources);

  final BenchResources resources;

  String get name;
  int get itemCount;

  final Node mount = Node(name: 'bench');

  /// Frames the whole field with roughly half of it inside the frustum,
  /// so frustum culling does real work.
  final Camera camera = PerspectiveCamera(
    position: Vector3(0, 60, -220),
    target: Vector3(0, 0, 60),
    fovFar: 400,
  );

  void build();

  void perFrame(int frame) {}
}

/// Populates [parent] with a 3-level tree ending in [leafCount] mesh
/// leaves laid out on an XZ grid, and returns the leaves.
List<Node> buildField(
  Node parent,
  BenchResources resources, {
  required int leafCount,
  Material? material,
  double spread = 320,
}) {
  final leaves = <Node>[];
  final mat = material ?? resources.opaque;
  final side = math.sqrt(leafCount).ceil();
  final spacing = spread / side;
  const groupSize = 256;
  Node? group;
  for (var i = 0; i < leafCount; i++) {
    if (i % groupSize == 0) {
      group = Node(name: 'group${i ~/ groupSize}');
      parent.add(group);
    }
    final x = (i % side - side / 2) * spacing;
    final z = (i ~/ side - side / 2) * spacing;
    final y = math.sin(i * 0.37) * 8;
    final leaf = Node(
      name: 'leaf$i',
      localTransform: Matrix4.translation(Vector3(x, y, z)),
      mesh: Mesh(resources.geometry, mat),
    );
    group!.add(leaf);
    leaves.add(leaf);
  }
  return leaves;
}

/// Rotates [node] in place around Y without allocating.
void spinNode(Node node, double angle) {
  final t = node.localTransform;
  final tx = t.storage[12], ty = t.storage[13], tz = t.storage[14];
  t.setIdentity();
  t.rotateY(angle);
  t.setTranslationRaw(tx, ty, tz);
  node.markTransformDirty();
}

/// Fully static field. Isolates the per-item pre-pass refresh floor (walk,
/// transform copy, bounds recompute) with zero movers.
class StaticField extends Scenario {
  StaticField(super.resources, {this.leafCount = 10240});

  final int leafCount;

  @override
  String get name => 'static_${leafCount ~/ 1024}k';

  @override
  int get itemCount => leafCount;

  @override
  void build() => buildField(mount, resources, leafCount: leafCount);
}

/// A fraction of the field rotates each frame. Stresses dirty propagation,
/// world transform recompute, bounds refresh, and BVH refit.
class MoversField extends Scenario {
  MoversField(
    super.resources, {
    this.leafCount = 10240,
    this.moverFraction = 0.1,
  });

  final int leafCount;
  final double moverFraction;
  late final List<Node> _movers;

  @override
  String get name =>
      'movers_${(moverFraction * 100).round()}pct_${leafCount ~/ 1024}k';

  @override
  int get itemCount => leafCount;

  @override
  void build() {
    final leaves = buildField(mount, resources, leafCount: leafCount);
    final step = (1 / moverFraction).round();
    _movers = [for (var i = 0; i < leaves.length; i += step) leaves[i]];
  }

  @override
  void perFrame(int frame) {
    final angle = frame * 0.02;
    for (final mover in _movers) {
      spinNode(mover, angle);
    }
  }
}

/// Translucent field. Every visible item becomes a depth-sorted record, so
/// this stresses per-frame record allocation and the back-to-front sort.
class TranslucentField extends Scenario {
  TranslucentField(super.resources, {this.leafCount = 4096});

  final int leafCount;

  @override
  String get name => 'translucent_${leafCount ~/ 1024}k';

  @override
  int get itemCount => leafCount;

  @override
  void build() => buildField(
    mount,
    resources,
    leafCount: leafCount,
    material: resources.translucent,
  );
}

/// Static field plus point lights. Stresses the per-frame light scatter
/// (BVH queries per light) and per-item light list assembly.
class LitField extends Scenario {
  LitField(super.resources, {this.leafCount = 10240, this.lightCount = 256});

  final int leafCount;
  final int lightCount;

  @override
  String get name => 'lights_${lightCount}_${leafCount ~/ 1024}k';

  @override
  int get itemCount => leafCount;

  @override
  void build() {
    buildField(mount, resources, leafCount: leafCount);
    final side = math.sqrt(lightCount).ceil();
    const spread = 320.0;
    final spacing = spread / side;
    for (var i = 0; i < lightCount; i++) {
      final x = (i % side - side / 2) * spacing;
      final z = (i ~/ side - side / 2) * spacing;
      final light = Node(
        name: 'light$i',
        localTransform: Matrix4.translation(Vector3(x, 12, z)),
      );
      light.addComponent(
        PointLightComponent(PointLight(intensity: 5, range: 25)),
      );
      mount.add(light);
    }
  }
}

/// One item with a large instance set. Stresses the per-frame instance
/// transform packing and the instanced encode path.
class InstancedField extends Scenario {
  InstancedField(super.resources, {this.instanceCount = 50000});

  final int instanceCount;

  @override
  String get name => 'instanced_${instanceCount ~/ 1000}k';

  @override
  int get itemCount => 1;

  @override
  void build() {
    final instanced = InstancedMesh(
      geometry: resources.geometry,
      material: resources.opaque,
    );
    final side = math.pow(instanceCount, 1 / 3).ceil();
    const spread = 200.0;
    final spacing = spread / side;
    final transform = Matrix4.identity();
    for (var i = 0; i < instanceCount; i++) {
      final x = (i % side - side / 2) * spacing;
      final y = ((i ~/ side) % side - side / 2) * spacing * 0.25;
      final z = (i ~/ (side * side) - side / 2) * spacing;
      transform.setTranslationRaw(x, y, z);
      instanced.addInstance(transform);
    }
    final node = Node(name: 'instanced');
    node.addComponent(InstancedMeshComponent(instanced));
    mount.add(node);
  }
}

/// Adds and removes a batch of nodes every frame on top of a static base.
/// Stresses mount/unmount, render item registration, and BVH rebuild.
class ChurnField extends Scenario {
  ChurnField(
    super.resources, {
    this.baseCount = 10240,
    this.churnPerFrame = 512,
  });

  final int baseCount;
  final int churnPerFrame;
  final Node _churnParent = Node(name: 'churn');
  final List<Node> _live = [];
  var _serial = 0;

  @override
  String get name => 'churn_${churnPerFrame}_${baseCount ~/ 1024}k';

  @override
  int get itemCount => baseCount + churnPerFrame;

  @override
  void build() {
    buildField(mount, resources, leafCount: baseCount);
    mount.add(_churnParent);
  }

  @override
  void perFrame(int frame) {
    while (_live.length > churnPerFrame) {
      _churnParent.remove(_live.removeAt(0));
    }
    final rng = math.Random(frame);
    for (var i = 0; i < churnPerFrame; i++) {
      final leaf = Node(
        name: 'churn${_serial++}',
        localTransform: Matrix4.translation(
          Vector3(
            rng.nextDouble() * 320 - 160,
            rng.nextDouble() * 16 - 8,
            rng.nextDouble() * 320 - 160,
          ),
        ),
        mesh: Mesh(resources.geometry, resources.opaque),
      );
      _churnParent.add(leaf);
      _live.add(leaf);
    }
  }
}

/// A lit field under a shadowed sun, every leaf turning. Where the unlit
/// fields isolate the CPU walk, this one adds the lit shader, the shadow
/// cascades and their culling.
class LitShadowField extends Scenario {
  LitShadowField(super.resources, {this.leafCount = 4096});

  final int leafCount;
  late List<Node> _leaves;

  @override
  String get name => 'lit_shadow_${leafCount ~/ 1024}k';
  @override
  int get itemCount => leafCount;

  @override
  void build() {
    mount.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(castsShadow: true, shadowMaxDistance: 400.0),
          Vector3(-0.4, -1.0, 0.35),
        ),
      ),
    );
    final lit = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(0.85, 0.62, 0.38, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.6
      ..vertexColorWeight = 0.0;
    mount.add(
      Node(
        localTransform: Matrix4.translation(Vector3(0, -12, 0)),
        mesh: Mesh(PlaneGeometry(width: 400, depth: 400), lit),
      ),
    );
    _leaves = buildField(mount, resources, leafCount: leafCount, material: lit);
  }

  @override
  void perFrame(int frame) {
    final angle = frame * 0.02;
    for (final leaf in _leaves) {
      spinNode(leaf, angle);
    }
  }
}

/// A still field of many different small meshes in a few materials, the
/// shape of an architectural or mechanical scene: nothing repeats enough to
/// instance, so each mesh is its own draw unless the engine batches them.
class MixedStaticField extends Scenario {
  MixedStaticField(
    super.resources, {
    this.leafCount = 10240,
    this.geometryCount = 96,
    this.materialCount = 8,
  });

  final int leafCount;
  final int geometryCount;
  final int materialCount;

  @override
  String get name => 'mixed_static_${leafCount ~/ 1024}k';

  @override
  int get itemCount => leafCount;

  @override
  void build() {
    final geometries = <Geometry>[
      for (var i = 0; i < geometryCount; i++)
        switch (i % 4) {
          0 => CuboidGeometry(
            Vector3(
              0.6 + (i % 7) * 0.2,
              0.5 + (i % 5) * 0.3,
              0.7 + (i % 3) * 0.4,
            ),
          ),
          1 => CylinderGeometry(
            bottomRadius: 0.4 + (i % 5) * 0.1,
            topRadius: 0.3 + (i % 3) * 0.15,
            height: 0.8 + (i % 6) * 0.2,
            radialSegments: 8 + (i % 3) * 4,
          ),
          2 => SphereGeometry(
            radius: 0.4 + (i % 4) * 0.15,
            segments: 8 + (i % 3) * 2,
            rings: 5 + (i % 3),
          ),
          _ => TorusGeometry(
            radius: 0.5 + (i % 4) * 0.1,
            tubeRadius: 0.15 + (i % 3) * 0.05,
            radialSegments: 10 + (i % 3) * 2,
            tubularSegments: 6,
          ),
        },
    ];
    final materials = <Material>[
      for (var i = 0; i < materialCount; i++)
        UnlitMaterial()
          ..baseColorFactor = Vector4(
            0.3 + 0.6 * ((i * 37) % 10) / 10,
            0.3 + 0.6 * ((i * 53) % 10) / 10,
            0.3 + 0.6 * ((i * 71) % 10) / 10,
            1.0,
          ),
    ];
    final side = math.sqrt(leafCount).ceil();
    const spread = 320.0;
    final spacing = spread / side;
    const groupSize = 256;
    Node? group;
    for (var i = 0; i < leafCount; i++) {
      if (i % groupSize == 0) {
        group = Node(name: 'group${i ~/ groupSize}');
        mount.add(group);
      }
      final x = (i % side - side / 2) * spacing;
      final z = (i ~/ side - side / 2) * spacing;
      final y = math.sin(i * 0.37) * 8;
      // A stride coprime to both counts, so every pairing turns up.
      final transform = Matrix4.translation(Vector3(x, y, z))
        ..rotateY(i * 0.61);
      group!.add(
        Node(
          name: 'leaf$i',
          localTransform: transform,
          mesh: Mesh(
            geometries[(i * 7) % geometryCount],
            materials[(i * 5) % materialCount],
          ),
        ),
      );
    }
  }
}

/// A building of closed rooms, each full of small props, seen from inside one
/// room. Every other room is inside the view frustum and behind a wall, so
/// frustum culling keeps what occlusion culling would drop.
///
/// With [hideOccluded] the props of every room but the camera's are hidden,
/// which is what perfect occlusion culling at no cost would draw.
class InteriorField extends Scenario {
  InteriorField(
    super.resources, {
    this.roomsPerSide = 8,
    this.propsPerRoom = 160,
    this.movers = false,
  });

  final int roomsPerSide;
  final int propsPerRoom;

  /// Whether every prop spins, so none of them can be batched.
  final bool movers;

  /// Hides what the walls hide. Set before [build].
  bool hideOccluded = false;

  static const double _roomSize = 24;
  static const double _wallHeight = 12;

  final List<Node> _props = [];

  @override
  String get name =>
      'interior_${movers ? 'movers_' : ''}'
      '${roomsPerSide * roomsPerSide * propsPerRoom ~/ 1024}k';

  @override
  int get itemCount => roomsPerSide * roomsPerSide * propsPerRoom;

  // The camera stands in a room at the near edge and looks down the building.
  int get _cameraColumn => roomsPerSide ~/ 2;

  @override
  Camera get camera => _camera;
  late final Camera _camera = PerspectiveCamera(
    position: Vector3(
      (_cameraColumn - roomsPerSide / 2 + 0.5) * _roomSize,
      _wallHeight * 0.55,
      (-roomsPerSide / 2 + 0.2) * _roomSize,
    ),
    target: Vector3(
      (_cameraColumn - roomsPerSide / 2 + 0.5) * _roomSize,
      _wallHeight * 0.3,
      0,
    ),
    fovFar: 400,
  );

  @override
  void build() {
    final half = roomsPerSide * _roomSize / 2;
    final wall = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(0.75, 0.74, 0.7, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.8
      ..vertexColorWeight = 0.0;
    mount.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(intensity: 3.0),
          Vector3(-0.3, -1.0, 0.4),
        ),
      ),
    );
    mount.add(
      Node(
        name: 'floor',
        mesh: Mesh(PlaneGeometry(width: half * 2, depth: half * 2), wall),
      ),
    );
    final alongX = CuboidGeometry(Vector3(half * 2, _wallHeight, 0.5));
    final alongZ = CuboidGeometry(Vector3(0.5, _wallHeight, half * 2));
    for (var i = 0; i <= roomsPerSide; i++) {
      final offset = -half + i * _roomSize;
      mount.add(
        Node(
          name: 'wallX$i',
          localTransform: Matrix4.translation(
            Vector3(0, _wallHeight / 2, offset),
          ),
          mesh: Mesh(alongX, wall),
        ),
      );
      mount.add(
        Node(
          name: 'wallZ$i',
          localTransform: Matrix4.translation(
            Vector3(offset, _wallHeight / 2, 0),
          ),
          mesh: Mesh(alongZ, wall),
        ),
      );
    }

    final geometries = <Geometry>[
      for (var i = 0; i < 24; i++)
        switch (i % 3) {
          0 => CuboidGeometry(
            Vector3(
              0.6 + (i % 5) * 0.2,
              0.6 + (i % 4) * 0.3,
              0.6 + (i % 3) * 0.3,
            ),
          ),
          1 => CylinderGeometry(
            bottomRadius: 0.4 + (i % 4) * 0.1,
            topRadius: 0.3 + (i % 3) * 0.1,
            height: 0.8 + (i % 5) * 0.2,
            radialSegments: 10,
          ),
          _ => SphereGeometry(
            radius: 0.4 + (i % 4) * 0.12,
            segments: 10,
            rings: 6,
          ),
        },
    ];
    final materials = <Material>[
      for (var i = 0; i < 6; i++)
        PhysicallyBasedMaterial()
          ..baseColorFactor = Vector4(
            0.3 + 0.6 * ((i * 37) % 10) / 10,
            0.3 + 0.6 * ((i * 53) % 10) / 10,
            0.3 + 0.6 * ((i * 71) % 10) / 10,
            1.0,
          )
          ..metallicFactor = 0.0
          ..roughnessFactor = 0.6
          ..vertexColorWeight = 0.0,
    ];
    final perRow = math.sqrt(propsPerRoom).ceil();
    final spacing = (_roomSize - 4) / perRow;
    var serial = 0;
    for (var rz = 0; rz < roomsPerSide; rz++) {
      for (var rx = 0; rx < roomsPerSide; rx++) {
        final room = Node(name: 'room${rx}_$rz');
        // Only the camera's own room is in sight.
        if (hideOccluded && !(rz == 0 && rx == _cameraColumn)) {
          room.visible = false;
        }
        mount.add(room);
        final cornerX = -half + rx * _roomSize + 2;
        final cornerZ = -half + rz * _roomSize + 2;
        for (var i = 0; i < propsPerRoom; i++, serial++) {
          final prop = Node(
            name: 'prop$serial',
            localTransform: Matrix4.translation(
              Vector3(
                cornerX + (i % perRow + 0.5) * spacing,
                0.8 + (serial % 5) * 1.4,
                cornerZ + (i ~/ perRow + 0.5) * spacing,
              ),
            )..rotateY(serial * 0.61),
            mesh: Mesh(
              geometries[(serial * 7) % geometries.length],
              materials[(serial * 5) % materials.length],
            ),
          );
          room.add(prop);
          _props.add(prop);
        }
      }
    }
  }

  @override
  void perFrame(int frame) {
    if (!movers) return;
    final angle = frame * 0.02;
    for (final prop in _props) {
      spinNode(prop, angle);
    }
  }
}

/// The scenarios the with-and-without-Flutter comparison runs, by name.
const List<String> comparisonScenarios = [
  'static_10k',
  'movers_100pct_10k',
  'instanced_50k',
  'lit_shadow_4k',
  'mixed_static_10k',
  'interior_10k',
  'interior_movers_10k',
];

/// Builds the scenario called [name], one of [comparisonScenarios].
Scenario scenarioNamed(String name, BenchResources resources) => switch (name) {
  'static_10k' => StaticField(resources),
  'movers_100pct_10k' => MoversField(resources, moverFraction: 1.0),
  'instanced_50k' => InstancedField(resources),
  'lit_shadow_4k' => LitShadowField(resources),
  'mixed_static_10k' => MixedStaticField(resources),
  'interior_10k' => InteriorField(resources),
  'interior_movers_10k' => InteriorField(resources, movers: true),
  _ => throw ArgumentError.value(name, 'name', 'Unknown scenario'),
};

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene/physics.dart' as sim;
import 'package:scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import '../../physics_encoding.dart';
import '../gltf/accessor.dart';
import '../gltf/draco/gltf_draco.dart';
import '../gltf/types.dart';

// `Rock-col` gets a triangle mesh collider and `Rock-convcol` a convex hull.
// Adding `only` (`Rock-colonly`) also stops the mesh drawing. Any letter case
// matches. A `.001` duplicate suffix can follow, then a `-split<N>` hint.
final RegExp _marker = RegExp(
  r'-(?<convex>conv)?col(?<only>only)?(?:\.\d+)?(?:-split\d+(?:\.\d+)?)?$',
  caseSensitive: false,
);

RegExpMatch? _markerOf(GltfNode node) => node.mesh == null || node.skin != null
    ? null
    : _marker.firstMatch(node.name ?? '');

/// Whether [node]'s name asks for a collider built from its mesh.
bool hasCollisionMarker(GltfNode node) => _markerOf(node) != null;

/// The mesh [node] draws, or null when it has none or its name ends in a
/// collision-only marker.
int? renderedMesh(GltfNode node) =>
    _markerOf(node)?.namedGroup('only') == null ? node.mesh : null;

/// Meshes used for collision and never drawn, so they need no geometry.
Set<int> collisionOnlyMeshes(GltfDocument doc) => {
  for (final shape in doc.physicsShapes) ?shape.mesh,
  for (final node in doc.nodes)
    if (renderedMesh(node) == null) ?node.mesh,
}..removeAll([for (final node in doc.nodes) ?renderedMesh(node)]);

/// Adds `rigidBody` and `collider` components to [document]'s nodes from the
/// OMI physics extensions and the collision name markers.
void emitPhysics(
  SceneDocument document,
  GltfDocument doc,
  Uint8List bufferData,
  List<LocalId> nodeIds,
) {
  final shapes = _ShapeBuilder(document, doc, bufferData);
  final children = {for (final node in doc.nodes) ...node.children};
  final visited = <int>{};
  for (final (index, material) in doc.physicsMaterials.indexed) {
    final friction = material.staticFriction;
    if (friction == null || friction == material.dynamicFriction) continue;
    sceneLog('glTF physics material $index ignores its staticFriction');
  }
  // A collider only attaches to a body on the same node, so move each one up
  // to the nearest node with motion and keep its offset.
  final pending = <({int index, Matrix4 parent, _Body? body})>[
    for (var i = doc.nodes.length - 1; i >= 0; i--)
      if (!children.contains(i))
        (index: i, parent: Matrix4.identity(), body: null),
  ];
  while (pending.isNotEmpty) {
    final (:index, :parent, body: inherited) = pending.removeLast();
    if (index < 0 || index >= doc.nodes.length || !visited.add(index)) continue;
    final source = doc.nodes[index];
    final node = document.nodes[nodeIds[index]]!;
    final world = parent.multiplied(node.transform.toMatrix4());
    final physics = source.physicsBody;
    final name = resolveGltfNodeName(source.name, index);

    var body = inherited;
    if (physics?.motion case final motion?) {
      final component = _rigidBody(motion, name);
      if (component != null) {
        node.components.add(component);
        body = (node: node, world: world);
        // TODO(gltf-physics-scaled-body): Move the scale off a dynamic body's
        // node and onto its children, so the simulated pose keeps the meshes
        // at the size the colliders were baked for.
        if (motion.type == 'dynamic' && _scaled(world)) {
          sceneLog(
            'glTF dynamic body "$name" is scaled, and simulating it resets '
            'the scale, so its meshes will not match its colliders',
          );
        }
      }
    }

    void addCollider(
      GltfPhysicsShape shape, {
      GltfPhysicsCollider? source,
      bool isTrigger = false,
    }) {
      try {
        final pose = _rigidPose(world);
        final origin = body == null ? pose : _rigidPose(body.world);
        final offset = origin == pose
            ? Matrix4.identity()
            : _snapped(Matrix4.inverted(origin).multiplied(pose));
        final scale = Matrix4.inverted(pose).multiplied(world)
          ..setTranslationRaw(0, 0, 0);
        final material = source?.material;
        (body?.node ?? node).components.add(
          ComponentSpec(
            'collider',
            properties: {
              'shape': shapes.build(shape, _snapped(scale)),
              if (material != null &&
                  material >= 0 &&
                  material < doc.physicsMaterials.length)
                'material': _material(doc.physicsMaterials[material]),
              if (isTrigger) 'isTrigger': const BoolValue(true),
              if (!offset.isIdentity()) 'localPose': Matrix4Value(offset),
            },
          ),
        );
      } catch (e) {
        sceneLog('glTF collider on "$name" skipped, $e');
      }
      // TODO(gltf-physics-filters): Map the document's collisionFilters onto
      // the collider's collisionLayer and collisionMask.
      if (source?.filtered ?? false) {
        sceneLog('glTF collider on "$name" ignores its collisionFilter');
      }
    }

    var authored = false;
    for (final collider in [physics?.collider, physics?.trigger]) {
      final shape = collider?.shape;
      if (shape == null) continue;
      authored = true;
      if (shape >= doc.physicsShapes.length) {
        sceneLog('glTF collider on "$name" skipped, no shape $shape');
        continue;
      }
      addCollider(
        doc.physicsShapes[shape],
        source: collider,
        isTrigger: identical(collider, physics?.trigger),
      );
    }
    if (source.skin != null && _marker.hasMatch(name)) {
      sceneLog('glTF name marker on skinned "$name" ignored');
    }
    final marker = authored ? null : _markerOf(source);
    if (marker != null) {
      addCollider(
        GltfPhysicsShape.ofMesh(
          source.mesh!,
          convex: marker.namedGroup('convex') != null,
        ),
      );
    }

    for (final child in source.children.reversed) {
      pending.add((index: child, parent: world, body: body));
    }
  }
}

typedef _Body = ({NodeSpec node, Matrix4 world});

// The pose physics uses for a node: no scale, only position and rotation.
Matrix4 _rigidPose(Matrix4 world) {
  final translation = Vector3.zero();
  final rotation = Quaternion.identity();
  final scale = Vector3.zero();
  world.decompose(translation, rotation, scale);
  final pose = Matrix4.compose(
    translation,
    rotation..normalize(),
    Vector3.all(1),
  );
  if (scale.storage.contains(0) || !pose.storage.every((v) => v.isFinite)) {
    throw const FormatException('its transform cannot be inverted');
  }
  return pose;
}

// Whether [world] carries a scale that a pose with unit scale would lose.
bool _scaled(Matrix4 world) {
  final scale = Vector3.zero();
  world.decompose(Vector3.zero(), Quaternion.identity(), scale);
  return scale.storage.any((v) => (v - 1).abs() > 1e-5);
}

// box3d checks for an exact identity, so drop the rounding noise.
Matrix4 _snapped(Matrix4 m) {
  final identity = Matrix4.identity();
  for (var i = 0; i < 16; i++) {
    if ((m.storage[i] - identity.storage[i]).abs() > 1e-5) return m;
  }
  return identity;
}

ComponentSpec? _rigidBody(GltfPhysicsMotion motion, String name) {
  final type = switch (motion.type) {
    'static' => 'fixed',
    'kinematic' => 'kinematic',
    'dynamic' => 'dynamic',
    _ => null,
  };
  if (type == null) {
    sceneLog('glTF motion on "$name" skipped, unknown type "${motion.type}"');
    return null;
  }
  // TODO(gltf-physics-motion): Give the rigidBody component properties for
  // initial velocity, center of mass, inertia and a fractional gravity factor,
  // then write them here.
  final ignored = [
    ...motion.unsupported,
    if (motion.gravityFactor != 0 && motion.gravityFactor != 1) 'gravityFactor',
  ];
  if (ignored.isNotEmpty) {
    sceneLog('glTF motion on "$name" ignores ${ignored.join(', ')}');
  }
  // TODO(gltf-physics-mass): The backends disagree on an authored mass.
  // rapier adds it to the mass the colliders give the body and box3d ignores
  // it. Make it the body's total mass in both.
  return ComponentSpec(
    'rigidBody',
    properties: {
      'type': StringValue(type),
      if (type == 'dynamic' && motion.mass > 0 && motion.mass < 1e30)
        'mass': DoubleValue(motion.mass),
      if (motion.gravityFactor == 0) 'useGravity': const BoolValue(false),
    },
  );
}

MapValue _material(GltfPhysicsMaterial material) {
  double orDefault(double value, double fallback) =>
      value >= 0 && value.isFinite ? value : fallback;
  sim.CombineRule rule(String? name) => switch (name) {
    'minimum' => sim.CombineRule.min,
    'maximum' => sim.CombineRule.max,
    'multiply' => sim.CombineRule.multiply,
    _ => sim.CombineRule.average,
  };
  return encodePhysicsMaterial(
    sim.PhysicsMaterial(
      friction: orDefault(material.dynamicFriction, 0.6),
      restitution: orDefault(material.restitution, 0),
      frictionCombine: rule(material.frictionCombine),
      restitutionCombine: rule(material.restitutionCombine),
    ),
  );
}

class _ShapeBuilder {
  _ShapeBuilder(this.document, this.doc, this.bufferData);

  final SceneDocument document;
  final GltfDocument doc;
  final Uint8List bufferData;
  final Map<(int, bool, String), MapValue> _meshShapes = {};

  /// Encodes [shape] with [scale] baked in, because physics ignores node
  /// scale. Throws if the shape can't be used.
  MapValue build(GltfPhysicsShape shape, Matrix4 scale) {
    final convex = shape.type == 'convex';
    if (convex || shape.type == 'trimesh') {
      final linear = scale.getRotation().storage;
      final largest = linear.map((v) => v.abs()).reduce(math.max);
      final key = [
        largest.toStringAsPrecision(5),
        for (final v in linear) (v / largest * 1e5).round(),
      ].join(',');
      return _meshShapes[(shape.mesh ?? -1, convex, key)] ??=
          encodePhysicsShape(_mesh(shape.mesh, scale, convex), document);
    }
    final x = scale.getColumn(0).length;
    final y = scale.getColumn(1).length;
    final z = scale.getColumn(2).length;
    return encodePhysicsShape(switch (shape.type) {
      'box' => sim.BoxShape(
        halfExtents: Vector3(
          _positive(shape.size.x * x / 2),
          _positive(shape.size.y * y / 2),
          _positive(shape.size.z * z / 2),
        ),
      ),
      'sphere' => sim.SphereShape(
        radius: _positive(shape.radius * math.max(x, math.max(y, z))),
      ),
      'capsule' || 'cylinder' => _round(
        capsule: shape.type == 'capsule',
        bottom: shape.radiusBottom * math.max(x, z),
        top: shape.radiusTop * math.max(x, z),
        halfHeight: shape.height * y / 2,
      ),
      _ => throw FormatException('unsupported shape type "${shape.type}"'),
    }, document);
  }

  // Inertia grows with size^5 and overflows a 32-bit float past about 1e7.
  double _positive(double value) => value > 0 && value < 1e7
      ? value
      : throw const FormatException('its size is not a usable number');

  sim.Shape _round({
    required bool capsule,
    required double bottom,
    required double top,
    required double halfHeight,
  }) {
    if (bottom == top) {
      final radius = _positive(bottom);
      if (!capsule) {
        return sim.CylinderShape(
          radius: radius,
          halfHeight: _positive(halfHeight),
        );
      }
      return halfHeight == 0
          ? sim.SphereShape(radius: radius)
          : sim.CapsuleShape(radius: radius, halfHeight: _positive(halfHeight));
    }
    // The engine has no tapered shape, so build a hull from rings. Going over
    // 14 segments can hit box3d's hull limit.
    if (bottom < 0 || top < 0) _positive(-1);
    final points = <double>[];
    for (final (y, radius) in [
      (-_positive(halfHeight), bottom),
      (halfHeight, top),
    ]) {
      for (final latitude
          in capsule ? const [-90, -45, 0, 45, 90] : const [0]) {
        final angle = radians(latitude.toDouble());
        for (var i = 0; i < 12; i++) {
          final turn = i * math.pi / 6;
          points.addAll([
            radius * math.cos(angle) * math.cos(turn),
            y + radius * math.sin(angle),
            radius * math.cos(angle) * math.sin(turn),
          ]);
        }
      }
    }
    return _hull(Float32List.fromList(points));
  }

  sim.Shape _mesh(int? index, Matrix4 scale, bool convex) {
    if (index == null || index < 0 || index >= doc.meshes.length) {
      throw const FormatException('its mesh does not exist');
    }
    // Render meshes repeat vertices along seams. Merge them by position.
    final ids = <(double, double, double), int>{};
    final vertices = <double>[];
    final indices = <int>[];
    for (final primitive in doc.meshes[index].primitives) {
      if (primitive.mode != 4) continue;
      final (positions, corners) = _triangles(primitive);
      for (var i = 0; i + 2 < corners.length; i += 3) {
        final triangle = [
          for (var c = i; c < i + 3; c++)
            Vector3.array(positions, corners[c] * 3),
        ];
        final [a, b, c] = triangle;
        final area = (b - a).cross(c - a).length2;
        if (!area.isFinite) {
          throw const FormatException('its mesh has a non-finite position');
        }
        if (area == 0) continue;
        for (final v in triangle) {
          indices.add(
            ids.putIfAbsent((v.x, v.y, v.z), () {
              vertices.addAll(scale.transform3(v).storage);
              return ids.length;
            }),
          );
        }
      }
    }
    if (indices.isEmpty) {
      throw const FormatException('its mesh has no triangles');
    }
    final points = Float32List.fromList(vertices);
    if (convex) return _hull(points);
    if (scale.determinant() < 0) {
      for (var i = 0; i < indices.length; i += 3) {
        final swap = indices[i + 1];
        indices[i + 1] = indices[i + 2];
        indices[i + 2] = swap;
      }
    }
    return sim.TriMeshShape(
      vertices: points,
      indices: Uint32List.fromList(indices),
    );
  }

  (Float32List, List<int>) _triangles(GltfMeshPrimitive primitive) {
    var accessors = doc.accessors;
    var views = doc.bufferViews;
    var data = bufferData;
    if (primitive.draco != null) {
      final decoded = decodeDracoPrimitive(
        primitive: primitive,
        accessors: accessors,
        bufferViews: views,
        bufferData: data,
      );
      accessors = decoded.accessors;
      views = decoded.bufferViews;
      data = decoded.bufferData;
    }
    final position = accessors[primitive.attributes['POSITION']!];
    final positions = readAccessorAsFloat32(position, views, data);
    final indices = primitive.indices;
    return (
      positions,
      indices == null
          ? List.generate(positions.length ~/ 3, (i) => i)
          : readAccessorAsUint32(accessors[indices], views, data),
    );
  }

  // The backends reject flat or needle-thin hulls, and then the collider throws
  // on mount. NaN fails these checks too.
  sim.ConvexHullShape _hull(Float32List points) {
    final p = [
      for (var i = 0; i < points.length; i += 3) Vector3.array(points, i),
    ];
    Vector3 farthest(double Function(Vector3) distance) =>
        p.reduce((best, v) => distance(v) > distance(best) ? v : best);
    final along = farthest((v) => v.distanceToSquared(p.first)) - p.first;
    final length = along.length;
    final across = along.cross(
      farthest((v) => along.cross(v - p.first).length2) - p.first,
    );
    final width = across.length / length;
    across.normalize();
    final thickness = p
        .map((v) => across.dot(v - p.first).abs())
        .reduce(math.max);
    if (width > length * 1e-3 && thickness > length * 1e-4) {
      return sim.ConvexHullShape(points: points);
    }
    throw const FormatException('its convex hull is flat');
  }
}

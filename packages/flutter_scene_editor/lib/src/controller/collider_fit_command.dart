import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:scene/physics.dart';
import 'package:scene/scene.dart' hide NodeChange;
import 'package:scene3d/physics.dart' show RigidBody;
import 'package:scene3d/scene.dart'
    show InstancedMeshComponent, MeshComponent, Node;
// ignore: implementation_imports
import 'package:scene3d/src/fscene/realize/physics_codecs.dart';
import 'package:vector_math/vector_math.dart';

const fitColliderToMeshCommand = 'fitColliderToMesh';

enum ColliderFitShape {
  box('Box'),
  sphere('Sphere'),
  capsule('Capsule'),
  convexHull('Convex hull'),
  triMesh('Triangle mesh');

  const ColliderFitShape(this.label);

  final String label;
}

/// Builds a document edit from the host's realized mesh geometry.
CommandEntry colliderFitCommand(
  Node? Function(LocalId) liveNode,
) => CommandEntry(
  name: fitColliderToMeshCommand,
  category: 'Physics',
  doc:
      'Fit an existing collider to its node and descendants. Box, sphere, '
      'and capsule enclose subtree bounds. Convex hull and triangle mesh '
      'use readable triangle geometry. Triangle meshes are for static '
      'surfaces. Run this command on its own.',
  batchable: false,
  paramSchema: const [
    ParamSpec(name: 'nodeId', type: ParamType.nodeRef, label: 'Node'),
    ParamSpec(
      name: 'shape',
      type: ParamType.string,
      label: 'Shape',
      description: 'One of box, sphere, capsule, convexHull, or triMesh.',
    ),
  ],
  execute: (ctx, params) {
    final id = requireNodeId(params, 'nodeId');
    final node = ctx.document.node(id);
    final collider = node?.components
        .where((component) => component.type == 'collider')
        .firstOrNull;
    if (node == null || collider == null) {
      throw const CommandException('Select a node with an editable collider');
    }
    final kindName = requireString(params, 'shape');
    final kind = ColliderFitShape.values.asNameMap()[kindName];
    if (kind == null) {
      throw CommandException('Unknown collider fit shape: $kindName');
    }
    final live = liveNode(id);
    if (live == null) {
      throw const CommandException('The node is not loaded in the viewport');
    }
    final body = live.getComponent<RigidBody>();
    if (kind == ColliderFitShape.triMesh &&
        body != null &&
        body.type != BodyType.fixed) {
      throw const CommandException(
        'Use a convex hull or primitive for a moving rigid body',
      );
    }
    final (shape, pose) = _fit(live, kind);
    // The codec allocates bulk buffers into a scratch pool with ids from
    // the edited document. Only committing the transaction installs them.
    final scratch = SceneDocument(allocator: ctx.document.allocator);
    final encodedShape = encodePhysicsShape(shape, scratch);
    return Transaction(
      name: 'Fit collider (${kind.label})',
      records: [
        for (final payload in scratch.payloads.values)
          ChangeRecord(
            targetId: payload.id,
            slot: ChangeSlot.poolPayload,
            oldValue: const PayloadChange(null),
            newValue: PayloadChange(payload),
          ),
        ChangeRecord(
          targetId: id,
          slot: ChangeSlot.components,
          oldValue: ComponentListChange(List.of(node.components)),
          newValue: ComponentListChange([
            for (final component in node.components)
              if (identical(component, collider))
                ComponentSpec(
                  component.type,
                  properties: {
                    ...component.properties,
                    'shape': encodedShape,
                    'localPose': Matrix4Value(pose),
                  },
                  unknown: component.unknown,
                )
              else
                component,
          ]),
        ),
      ],
    );
  },
);

(Shape, Matrix4) _fit(Node node, ColliderFitShape kind) {
  if (!_isRigidTransform(node.globalTransform)) {
    throw const CommandException(
      'The collider node needs an unscaled world transform. '
      'Put the scaled mesh below an unscaled collider node and fit again.',
    );
  }
  if (kind == ColliderFitShape.convexHull || kind == ColliderFitShape.triMesh) {
    try {
      final mesh = node.extractMeshData();
      if (!mesh.positions.every((coordinate) => coordinate.isFinite)) {
        throw const CommandException(
          'The mesh has non-finite vertex positions',
        );
      }
      if (kind == ColliderFitShape.triMesh) {
        final shape = mesh.toTriMeshShape();
        if (!_hasTriangleArea(shape)) {
          throw const CommandException(
            'A triangle mesh collider needs at least one triangle with area',
          );
        }
        return (shape, Matrix4.identity());
      }
      if (!_spansVolume(mesh.positions)) {
        throw const CommandException(
          'A convex hull needs non-coplanar vertices. '
          'Use a triangle mesh or primitive for a flat mesh.',
        );
      }
      return (mesh.toConvexHullShape(), Matrix4.identity());
    } on StateError catch (error) {
      throw CommandException(error.message);
    }
  }

  final bounds = _meshBounds(node);
  if (bounds == null) {
    throw const CommandException('The subtree has no finite mesh bounds');
  }
  final center = bounds.center;
  final half = (bounds.max - bounds.min) * 0.5;
  if (!center.storage.every((coordinate) => coordinate.isFinite) ||
      !half.storage.every((extent) => extent.isFinite && extent >= 0)) {
    throw const CommandException('The subtree has no finite mesh bounds');
  }

  // A plane can still use a primitive collider. Give zero-width axes enough
  // thickness for physics backends to build a volume.
  const minExtent = 0.0001;
  final pose = Matrix4.translation(center);
  if (kind == ColliderFitShape.box) {
    Vector3.max(half, Vector3.all(minExtent), half);
    return (BoxShape(halfExtents: half), pose);
  }
  if (kind == ColliderFitShape.sphere) {
    return (SphereShape(radius: math.max(half.length, minExtent)), pose);
  }

  // Capsules run along local Y. The segment spans the longest bound axis,
  // and the radius reaches the corners of the perpendicular cross section.
  if (half.x > half.y && half.x >= half.z) {
    pose.rotateZ(-math.pi / 2);
    half.setValues(half.y, half.x, half.z);
  } else if (half.z > half.y) {
    pose.rotateX(math.pi / 2);
    half.setValues(half.x, half.z, half.y);
  }
  final radius = math.sqrt(half.x * half.x + half.z * half.z);
  return (
    CapsuleShape(
      radius: math.max(radius, minExtent),
      halfHeight: math.max(half.y, minExtent),
    ),
    pose,
  );
}

/// Unions mesh bounds in collider space. The render subtree bound also
/// treats empty descendant nodes as unbounded, but they add no geometry here.
Aabb3? _meshBounds(Node root) {
  Aabb3? result;
  void visit(Node node, Matrix4 transform) {
    if (node.getComponent<InstancedMeshComponent>() != null) {
      throw const CommandException('Cannot fit an instanced mesh');
    }
    for (final component in node.getComponents<MeshComponent>()) {
      for (final primitive in component.mesh.primitives) {
        final bounds = primitive.geometry.localBounds;
        if (bounds == null) {
          throw CommandException('Mesh on "${node.name}" has no finite bounds');
        }
        final transformed = Aabb3.copy(bounds)..transform(transform);
        if (result case final existing?) {
          existing.hull(transformed);
        } else {
          result = transformed;
        }
      }
    }
    for (final child in node.children) {
      visit(child, transform.multiplied(child.localTransform));
    }
  }

  visit(root, Matrix4.identity());
  return result;
}

// Physics body poses carry translation and a proper rotation only.
bool _isRigidTransform(Matrix4 transform) {
  const tolerance = 1e-5;
  bool near(double actual, double expected) =>
      (actual - expected).abs() <= tolerance;
  final rotation = transform.getRotation();
  final x = rotation.getColumn(0);
  final y = rotation.getColumn(1);
  final z = rotation.getColumn(2);
  return transform.storage.every((coordinate) => coordinate.isFinite) &&
      near(transform.entry(3, 0), 0) &&
      near(transform.entry(3, 1), 0) &&
      near(transform.entry(3, 2), 0) &&
      near(transform.entry(3, 3), 1) &&
      near(x.length2, 1) &&
      near(y.length2, 1) &&
      near(z.length2, 1) &&
      near(x.dot(y), 0) &&
      near(x.dot(z), 0) &&
      near(y.dot(z), 0) &&
      rotation.determinant() > 0;
}

bool _spansVolume(Float32List coordinates) {
  if (coordinates.length < 12) return false;
  final origin = Vector3(coordinates[0], coordinates[1], coordinates[2]);
  final offset = Vector3.zero();
  final axis = Vector3.zero();
  final normal = Vector3.zero();
  final cross = Vector3.zero();
  void readOffset(int index) {
    offset.setValues(
      coordinates[index] - origin.x,
      coordinates[index + 1] - origin.y,
      coordinates[index + 2] - origin.z,
    );
  }

  for (var i = 3; i < coordinates.length; i += 3) {
    readOffset(i);
    if (offset.length2 > axis.length2) axis.setFrom(offset);
  }
  final tolerance = axis.length * 1e-6;
  if (tolerance == 0) return false;
  axis.normalize();
  for (var i = 3; i < coordinates.length; i += 3) {
    readOffset(i);
    offset.crossInto(axis, cross);
    if (cross.length2 > normal.length2) normal.setFrom(cross);
  }
  if (normal.length <= tolerance) return false;
  normal.normalize();
  for (var i = 3; i < coordinates.length; i += 3) {
    readOffset(i);
    if (offset.dot(normal).abs() > tolerance) return true;
  }
  return false;
}

bool _hasTriangleArea(TriMeshShape shape) {
  final a = Vector3.zero();
  final b = Vector3.zero();
  final c = Vector3.zero();
  final cross = Vector3.zero();
  void readPoint(int corner, Vector3 point) {
    final i = shape.indices[corner] * 3;
    point.setValues(
      shape.vertices[i],
      shape.vertices[i + 1],
      shape.vertices[i + 2],
    );
  }

  for (var i = 0; i < shape.indices.length; i += 3) {
    readPoint(i, a);
    readPoint(i + 1, b);
    readPoint(i + 2, c);
    b.sub(a);
    c.sub(a);
    if (b.crossInto(c, cross).length2 > 0) return true;
  }
  return false;
}

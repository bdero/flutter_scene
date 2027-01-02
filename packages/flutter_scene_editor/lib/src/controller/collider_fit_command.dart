import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:scene/physics.dart';
import 'package:scene/scene.dart' hide NodeChange;
import 'package:scene_3d/physics.dart' show NodePoseTarget, RigidBody;
import 'package:scene_3d/scene.dart'
    show InstancedMeshComponent, MeshComponent, Node;
// ignore: implementation_imports
import 'package:scene_3d/src/fscene/realize/physics_codecs.dart';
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
      'and capsule are sized from the subtree bounds, the capsule along its '
      'longest axis. Convex hull and triangle mesh use readable triangle '
      'geometry. Triangle meshes are for static surfaces. A static collider '
      'bakes node scale into its shape, and a moving body needs an unscaled '
      'node. Skinned meshes fit their bind pose. Run this command on its '
      'own.',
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
    final (shape, pose) = _fit(
      live,
      kind,
      moving: body != null && body.type != BodyType.fixed,
    );
    // The codec allocates bulk buffers into a scratch pool with ids from
    // the edited document. Only committing the transaction installs them.
    final scratch = SceneDocument(allocator: ctx.document.allocator);
    final encodedShape = encodePhysicsShape(shape, scratch);
    final components = [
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
    ];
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
          newValue: ComponentListChange(components),
        ),
        // A refit would otherwise leave the replaced hull or mesh buffers in
        // the saved document.
        for (final payload in _orphanedPayloads(
          ctx.document,
          collider.properties['shape'],
          id,
          components,
        ))
          ChangeRecord(
            targetId: payload.id,
            slot: ChangeSlot.poolPayload,
            oldValue: PayloadChange(payload),
            newValue: const PayloadChange(null),
          ),
      ],
    );
  },
);

/// The payloads [replaced] names that nothing in [document] will name once
/// node [id] holds [components].
List<PayloadSpec> _orphanedPayloads(
  SceneDocument document,
  PropertyValue? replaced,
  LocalId id,
  List<ComponentSpec> components,
) {
  // Shapes name their payloads by id token.
  void visit(PropertyValue? value, void Function(LocalId) found) {
    switch (value) {
      case StringValue(:final value):
        try {
          found(LocalId.parse(value));
        } on FormatException {
          // Any other string.
        }
      case ListValue(:final values):
        for (final element in values) {
          visit(element, found);
        }
      case MapValue(:final values):
        for (final element in values.values) {
          visit(element, found);
        }
      default:
    }
  }

  final orphans = <LocalId>{};
  visit(replaced, (payload) {
    if (document.payloads.containsKey(payload)) orphans.add(payload);
  });
  if (orphans.isEmpty) return const [];
  for (final node in document.nodes.values) {
    for (final component in node.id == id ? components : node.components) {
      for (final value in component.properties.values) {
        visit(value, orphans.remove);
      }
    }
    final instance = node.instance;
    if (instance == null) continue;
    for (final override in instance.overrides) {
      visit(override.value, orphans.remove);
    }
    for (final member in instance.memberComponents) {
      for (final value in member.component.properties.values) {
        visit(value, orphans.remove);
      }
    }
  }
  orphans.removeWhere((payload) => isPayloadReferenced(document, payload));
  return [for (final payload in orphans) document.payloads[payload]!];
}

(Shape, Matrix4) _fit(
  Node node,
  ColliderFitShape kind, {
  required bool moving,
}) {
  final world = node.globalTransform;
  if (!world.storage.every((coordinate) => coordinate.isFinite)) {
    throw const CommandException('The node has no finite world transform');
  }
  // Maps the node's space to the collider's. A body pose carries no scale,
  // so a static collider gets the node's world scale baked into its shape.
  final frame = Matrix4.identity();
  if (!_isRigidTransform(world)) {
    if (moving) {
      throw const CommandException(
        'A moving rigid body needs an unscaled world transform. '
        'Put the scaled mesh below an unscaled body node and fit again.',
      );
    }
    frame
      ..setFromTranslationRotationScale(
        world.getTranslation(),
        NodePoseTarget(node).worldRotation,
        Vector3.all(1),
      )
      ..invert()
      ..multiply(world);
  }
  if (kind == ColliderFitShape.convexHull || kind == ColliderFitShape.triMesh) {
    try {
      final mesh = node.extractMeshData(transform: frame);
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

  final bounds = _meshBounds(node, frame);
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
    final radius =
        _farthestVertex(node, frame, center) ??
        math.max(half.x, math.max(half.y, half.z));
    return (SphereShape(radius: math.max(radius, minExtent)), pose);
  }

  // Capsules run along local Y. The longest bound axis becomes the capsule's,
  // the radius is the wider perpendicular half extent, and the caps stay
  // inside the bounds.
  if (half.x > half.y && half.x >= half.z) {
    pose.rotateZ(-math.pi / 2);
    half.setValues(half.y, half.x, half.z);
  } else if (half.z > half.y) {
    pose.rotateX(math.pi / 2);
    half.setValues(half.x, half.z, half.y);
  }
  final radius = math.max(math.max(half.x, half.z), minExtent);
  return (
    CapsuleShape(radius: radius, halfHeight: math.max(half.y - radius, 0)),
    pose,
  );
}

/// The largest distance from [center] to a vertex of the subtree, with
/// [frame] placing [root] in collider space. Null when some geometry keeps
/// no readable vertices.
double? _farthestVertex(Node root, Matrix4 frame, Vector3 center) {
  var farthest = 0.0;
  final point = Vector3.zero();
  bool visit(Node node, Matrix4 transform) {
    for (final component in node.getComponents<MeshComponent>()) {
      for (final primitive in component.mesh.primitives) {
        final geometry = primitive.geometry;
        if (!geometry.isReadable) return false;
        final positions = geometry.extractMeshData().positions;
        for (var i = 0; i + 2 < positions.length; i += 3) {
          point.setValues(positions[i], positions[i + 1], positions[i + 2]);
          transform.transform3(point);
          farthest = math.max(farthest, point.distanceToSquared(center));
        }
      }
    }
    for (final child in node.children) {
      if (!visit(child, transform.multiplied(child.localTransform))) {
        return false;
      }
    }
    return true;
  }

  return visit(root, frame) ? math.sqrt(farthest) : null;
}

/// Unions mesh bounds in collider space, with [frame] placing [root] there.
/// The render subtree bound also treats empty descendant nodes as unbounded,
/// but they add no geometry here.
Aabb3? _meshBounds(Node root, Matrix4 frame) {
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

  visit(root, frame);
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

import 'dart:typed_data';

import 'package:flutter_scene_editor/src/controller/collider_fit_command.dart';
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:flutter_scene_mcp/flutter_scene_mcp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/physics.dart';
import 'package:scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_3d/src/fscene/realize/physics_codecs.dart';
import 'package:scene_3d/physics.dart' show RigidBody;
import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';

class _CpuGeometry extends Geometry {
  _CpuGeometry({required bool flat}) {
    final depth = flat ? 0.0 : 6.0;
    final positions = Float32List.fromList([
      0,
      0,
      0,
      2,
      0,
      0,
      0,
      4,
      0,
      0,
      0,
      0,
      2,
      0,
      0,
      0,
      4,
      depth,
    ]);
    _data = MeshData(positions: positions, vertexCount: positions.length ~/ 3);
    setLocalBounds(Aabb3.minMax(Vector3.zero(), Vector3(2, 4, depth)), null);
  }

  /// Triangles over [points], bounded by their extent.
  _CpuGeometry.points(List<double> points, {this.isReadable = true}) {
    final positions = Float32List.fromList(points);
    _data = MeshData(positions: positions, vertexCount: positions.length ~/ 3);
    final min = Vector3.all(double.infinity);
    final max = Vector3.all(-double.infinity);
    for (var i = 0; i < points.length; i += 3) {
      final point = Vector3(points[i], points[i + 1], points[i + 2]);
      Vector3.min(min, point, min);
      Vector3.max(max, point, max);
    }
    setLocalBounds(Aabb3.minMax(min, max), null);
  }

  late final MeshData _data;

  @override
  bool isReadable = true;

  @override
  MeshData extractMeshData() => _data;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) => throw UnsupportedError('CPU geometry cannot render');
}

class _CpuMaterial extends Material {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) => throw UnsupportedError('CPU material cannot render');
}

({EditorSession session, NodeSpec spec, Node live}) _fixture({
  bool flat = false,
  Node? node,
}) {
  final document = SceneDocument();
  final spec = document.createNode(
    name: 'Target',
    root: true,
    components: [
      ComponentSpec(
        'collider',
        properties: {'isTrigger': const BoolValue(true)},
        unknown: const {'custom': 'kept'},
      ),
    ],
  );
  final live =
      node ??
      (Node(localTransform: Matrix4.rotationY(0.7))
        ..position = Vector3(100, 20, -8)
        ..add(Node(name: 'Empty sibling'))
        ..add(
          Node(
            localTransform: Matrix4.diagonal3(Vector3(3, 1, 0.5))
              ..setTranslation(Vector3(10, 4, -2)),
            mesh: Mesh(_CpuGeometry(flat: flat), _CpuMaterial()),
          ),
        ));
  final session = EditorSession(document);
  session.registry.register(
    colliderFitCommand((id) => id == spec.id ? live : null),
  );
  return (session: session, spec: spec, live: live);
}

Map<String, Object?> _params(NodeSpec node, String shape) => {
  'nodeId': node.id.toToken(),
  'shape': shape,
};

Shape? _shape(SceneDocument document, NodeSpec node) =>
    decodePhysicsShape(node.components.single.properties['shape'], document);

Matrix4 _pose(NodeSpec node) =>
    (node.components.single.properties['localPose'] as Matrix4Value).value;

/// The corners of an octahedron with the given half extents, as triangles.
List<double> _octahedron(double x, double y, double z) => [
  for (final sx in [-x, x])
    for (final sy in [-y, y])
      for (final sz in [-z, z]) ...[sx, 0, 0, 0, sy, 0, 0, 0, sz],
];

Matcher _near(List<double> expected) =>
    orderedEquals([for (final value in expected) closeTo(value, 1e-6)]);

void main() {
  test('primitive fits size from offset bounds in the owner frame', () {
    final h = _fixture();
    final document = h.session.document;

    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'box'));
    final box = _shape(document, h.spec) as BoxShape;
    expect(box.halfExtents.storage, [3, 2, 1.5]);
    expect(_pose(h.spec).getTranslation().storage, [13, 6, -0.5]);

    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'sphere'));
    final sphere = _shape(document, h.spec) as SphereShape;
    // Every vertex of this mesh sits on a corner of its bounds.
    expect(sphere.radius, closeTo(Vector3(3, 2, 1.5).length, 1e-6));
    expect(_pose(h.spec).getTranslation().storage, [13, 6, -0.5]);

    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'capsule'));
    final capsule = _shape(document, h.spec) as CapsuleShape;
    expect(capsule.radius, 2);
    expect(capsule.halfHeight, 1);
    expect(_pose(h.spec).transformed3(Vector3(0, 1, 0)).storage, [14, 6, -0.5]);
    expect(
      h.spec.components.single.properties['isTrigger'],
      const BoolValue(true),
    );
    expect(h.spec.components.single.unknown, {'custom': 'kept'});
  });

  test('a sphere fit reaches the farthest vertex, not the bounds corner', () {
    final h = _fixture(
      node: Node(
        mesh: Mesh(_CpuGeometry.points(_octahedron(1, 1, 1)), _CpuMaterial()),
      ),
    );
    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'sphere'));
    final sphere = _shape(h.session.document, h.spec) as SphereShape;
    expect(sphere.radius, closeTo(1, 1e-6));
  });

  test('a sphere fit without readable vertices uses the widest extent', () {
    final geometry = _CpuGeometry.points(
      _octahedron(1, 3, 2),
      isReadable: false,
    );
    final h = _fixture(node: Node(mesh: Mesh(geometry, _CpuMaterial())));
    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'sphere'));
    final sphere = _shape(h.session.document, h.spec) as SphereShape;
    expect(sphere.radius, 3);
  });

  test('a capsule fit keeps its caps inside the bounds', () {
    // 2 tall and 1 wide, standing on the ground.
    final character = Node(
      mesh: Mesh(_CpuGeometry.points(_octahedron(0.5, 1, 0.5)), _CpuMaterial()),
    )..position = Vector3(0, 1, 0);
    final h = _fixture(node: Node()..add(character));
    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'capsule'));
    final capsule = _shape(h.session.document, h.spec) as CapsuleShape;
    expect(capsule.radius, 0.5);
    expect(2 * (capsule.halfHeight + capsule.radius), 2);
    expect(_pose(h.spec).getTranslation().storage, [0, 1, 0]);

    // A mesh wider than it is long leaves no straight section.
    final disc = Node(
      mesh: Mesh(_CpuGeometry.points(_octahedron(2, 0.5, 2)), _CpuMaterial()),
    );
    final flat = _fixture(node: disc);
    flat.session.run(fitColliderToMeshCommand, _params(flat.spec, 'capsule'));
    final pill = _shape(flat.session.document, flat.spec) as CapsuleShape;
    expect(pill.radius, 2);
    expect(pill.halfHeight, 0);
  });

  test('a refit drops the payloads of the shape it replaces', () {
    final h = _fixture();
    final document = h.session.document;
    void fit(String shape) =>
        h.session.run(fitColliderToMeshCommand, _params(h.spec, shape));

    fit('triMesh');
    final mesh = document.payloads.keys.toSet();
    expect(mesh, hasLength(2));

    fit('triMesh');
    expect(document.payloads, hasLength(2));
    expect(document.payloads.keys.toSet().intersection(mesh), isEmpty);

    fit('convexHull');
    final hull = document.payloads.keys.toSet();
    expect(hull, hasLength(1));

    fit('box');
    expect(document.payloads, isEmpty);
    expect(readFsceneb(writeFsceneb(document)).payloads, isEmpty);

    expect(h.session.undo(), isTrue);
    expect(document.payloads.keys.toSet(), hull);
    expect(_shape(document, h.spec), isA<ConvexHullShape>());
    expect(h.session.undo(), isTrue);
    expect(document.payloads, hasLength(2));
    expect(_shape(document, h.spec), isA<TriMeshShape>());
    expect(h.session.undo(), isTrue);
    expect(document.payloads.keys.toSet(), mesh);
    expect(_shape(document, h.spec), isA<TriMeshShape>());
    expect(h.session.undo(), isTrue);
    expect(document.payloads, isEmpty);

    for (var i = 0; i < 4; i++) {
      expect(h.session.redo(), isTrue);
    }
    expect(document.payloads, isEmpty);
    expect(_shape(document, h.spec), isA<BoxShape>());
  });

  test('a refit keeps payloads another collider still names', () {
    final h = _fixture();
    final document = h.session.document;
    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'triMesh'));
    final shared = document.payloads.keys.toSet();
    final copy = document.createNode(
      name: 'Copy',
      root: true,
      components: [
        ComponentSpec(
          'collider',
          properties: {'shape': h.spec.components.single.properties['shape']!},
        ),
      ],
    );

    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'box'));
    expect(document.payloads.keys.toSet(), shared);
    expect(
      decodePhysicsShape(copy.components.single.properties['shape'], document),
      isA<TriMeshShape>(),
    );
  });

  test('a static collider bakes the scale above it into the shape', () {
    final h = _fixture();
    final document = h.session.document;
    Node(localTransform: Matrix4.diagonal3(Vector3.all(0.01))).add(h.live);

    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'box'));
    final box = _shape(document, h.spec) as BoxShape;
    expect(box.halfExtents.storage, _near([0.03, 0.02, 0.015]));
    expect(_pose(h.spec).getTranslation().storage, _near([0.13, 0.06, -0.005]));

    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'sphere'));
    final sphere = _shape(document, h.spec) as SphereShape;
    expect(sphere.radius, closeTo(Vector3(3, 2, 1.5).length * 0.01, 1e-6));

    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'triMesh'));
    final mesh = _shape(document, h.spec) as TriMeshShape;
    expect(_pose(h.spec).isIdentity(), isTrue);
    expect(
      mesh.vertices.sublist(0, 9),
      _near([0.1, 0.04, -0.02, 0.16, 0.04, -0.02, 0.1, 0.08, -0.02]),
    );

    // A fixed body is as static as no body.
    h.live.addComponent(RigidBody(type: BodyType.fixed));
    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'convexHull'));
    final hull = _shape(document, h.spec) as ConvexHullShape;
    expect(hull.points.sublist(15), _near([0.1, 0.08, 0.01]));
  });

  test('a static collider bakes its own uneven scale', () {
    final h = _fixture();
    h.live.scale = Vector3(2, 3, 4);
    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'box'));
    final box = _shape(h.session.document, h.spec) as BoxShape;
    expect(box.halfExtents.storage, _near([6, 6, 6]));
    expect(_pose(h.spec).getTranslation().storage, _near([26, 18, -2]));
  });

  for (final type in [BodyType.dynamic_, BodyType.kinematic]) {
    test('a scaled ${type.name} body refuses the fit', () {
      final h = _fixture();
      h.live
        ..scale = Vector3.all(2)
        ..addComponent(RigidBody(type: type));
      final before = h.session.toFscene();
      expect(
        () => h.session.run(fitColliderToMeshCommand, _params(h.spec, 'box')),
        throwsA(isA<CommandException>()),
      );
      expect(h.session.toFscene(), before);

      h.live.scale = Vector3.all(1);
      h.session.run(fitColliderToMeshCommand, _params(h.spec, 'box'));
      final box = _shape(h.session.document, h.spec) as BoxShape;
      expect(box.halfExtents.storage, [3, 2, 1.5]);
    });
  }

  for (final shape in ['convexHull', 'triMesh']) {
    test(
      '$shape fits over MCP, round-trips, and undoes its payloads',
      () async {
        final h = _fixture();
        final document = h.session.document;
        h.session.run(fitColliderToMeshCommand, _params(h.spec, 'box'));
        final before = h.spec.components.single;
        final surface = EditorToolSurface.of(h.session);
        final result = await surface.dispatch('run_command', {
          'command': fitColliderToMeshCommand,
          'params': _params(h.spec, shape),
        });
        expect(result['ok'], isTrue);
        expect(document.payloads, hasLength(shape == 'triMesh' ? 2 : 1));
        expect(_pose(h.spec).isIdentity(), isTrue);

        final reopened = readFsceneb(writeFsceneb(document));
        final restored = _shape(reopened, reopened.node(h.spec.id)!);
        final vertices = switch (restored) {
          ConvexHullShape(:final points) => points,
          TriMeshShape(:final vertices) => vertices,
          _ => fail('The packed collider could not be decoded'),
        };
        expect(vertices.sublist(0, 9), [10, 4, -2, 16, 4, -2, 10, 8, -2]);
        expect(vertices.sublist(15), [10, 8, 1]);
        if (restored is TriMeshShape) {
          expect(restored.indices, [0, 1, 2, 3, 4, 5]);
        }

        expect(h.session.undo(), isTrue);
        expect(h.spec.components.single, same(before));
        expect(document.payloads, isEmpty);
        expect(h.session.redo(), isTrue);
        expect(document.payloads, hasLength(shape == 'triMesh' ? 2 : 1));
      },
    );
  }

  test('invalid fits and batches leave the source document unchanged', () {
    final h = _fixture(flat: true);
    final before = h.session.toFscene();
    expect(
      () => h.session.run(
        fitColliderToMeshCommand,
        _params(h.spec, 'convexHull'),
      ),
      throwsA(isA<CommandException>()),
    );
    expect(h.session.toFscene(), before);
    expect(
      () => h.session.runAll([
        CommandCall('setNodeName', {
          'nodeId': h.spec.id.toToken(),
          'name': 'Changed',
        }),
        CommandCall(fitColliderToMeshCommand, _params(h.spec, 'box')),
      ]),
      throwsA(isA<BatchException>()),
    );
    expect(h.session.toFscene(), before);

    h.live.children.last.scale = Vector3.zero();
    expect(
      () => h.session.run(fitColliderToMeshCommand, _params(h.spec, 'triMesh')),
      throwsA(isA<CommandException>()),
    );
    expect(h.session.toFscene(), before);
  });
}

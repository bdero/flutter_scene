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
import 'package:scene3d/src/fscene/realize/physics_codecs.dart';
import 'package:scene3d/scene.dart';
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

  late final MeshData _data;

  @override
  bool get isReadable => true;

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
  final live = Node(localTransform: Matrix4.rotationY(0.7))
    ..position = Vector3(100, 20, -8)
    ..add(Node(name: 'Empty sibling'))
    ..add(
      Node(
        localTransform: Matrix4.diagonal3(Vector3(3, 1, 0.5))
          ..setTranslation(Vector3(10, 4, -2)),
        mesh: Mesh(_CpuGeometry(flat: flat), _CpuMaterial()),
      ),
    );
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

void main() {
  test('primitive fits enclose offset bounds in the owner frame', () {
    final h = _fixture();
    final document = h.session.document;

    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'box'));
    final box = _shape(document, h.spec) as BoxShape;
    expect(box.halfExtents.storage, [3, 2, 1.5]);
    expect(_pose(h.spec).getTranslation().storage, [13, 6, -0.5]);

    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'sphere'));
    final sphere = _shape(document, h.spec) as SphereShape;
    expect(sphere.radius, closeTo(Vector3(3, 2, 1.5).length, 1e-6));
    expect(_pose(h.spec).getTranslation().storage, [13, 6, -0.5]);

    h.session.run(fitColliderToMeshCommand, _params(h.spec, 'capsule'));
    final capsule = _shape(document, h.spec) as CapsuleShape;
    expect(capsule.halfHeight, 3);
    expect(capsule.radius, 2.5);
    expect(_pose(h.spec).transformed3(Vector3(0, 1, 0)).storage, [14, 6, -0.5]);
    expect(
      h.spec.components.single.properties['isTrigger'],
      const BoolValue(true),
    );
    expect(h.spec.components.single.unknown, {'custom': 'kept'});
  });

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

    h.live.scale = Vector3.all(2);
    expect(
      () => h.session.run(fitColliderToMeshCommand, _params(h.spec, 'box')),
      throwsA(isA<CommandException>()),
    );
    expect(h.session.toFscene(), before);
  });
}

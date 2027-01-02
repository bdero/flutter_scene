// Importing collision from the OMI physics extensions and -col node names.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/physics.dart';
import 'package:flutter_scene/scene.dart' show Node;
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';
import 'package:scene_3d/src/fscene/realize/physics_codecs.dart';
import 'package:scene_3d/src/fscene/realize/realize.dart';
import 'package:scene_3d/src/importer/in_memory_import.dart';
import 'package:scene_3d/src/runtime_importer/runtime_importer.dart';
import 'package:vector_math/vector_math.dart';

typedef _Json = Map<String, Object?>;

// Mesh 0 is a tetrahedron, mesh 1 is a single triangle, and mesh 2 has an index
// past the end of its vertices.
final Uint8List _buffer = () {
  final positions = Float32List.fromList([0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1]);
  final indices = Uint16List.fromList([
    ...[0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3],
    ...[0, 1, 9],
  ]);
  return Uint8List.fromList([
    ...positions.buffer.asUint8List(),
    ...indices.buffer.asUint8List(),
  ]);
}();

Uint8List _gltf({
  required List<_Json> nodes,
  List<Object?> shapes = const [],
  _Json document = const {},
  bool required = false,
  bool brokenMesh = false,
  int? mode,
}) {
  final children = {
    for (final node in nodes) ...(node['children'] as List<int>? ?? const []),
  };
  _Json mesh(int indices) => {
    'primitives': [
      {
        'attributes': {'POSITION': 0},
        'indices': indices,
        'mode': ?mode,
      },
    ],
  };
  return utf8.encode(
    jsonEncode({
      'asset': {'version': '2.0'},
      'extensionsUsed': ['OMI_physics_shape', 'OMI_physics_body'],
      if (required)
        'extensionsRequired': ['OMI_physics_shape', 'OMI_physics_body'],
      'extensions': {
        'OMI_physics_shape': {'shapes': shapes},
        'OMI_physics_body': document,
      },
      'scenes': [
        {
          'nodes': [
            for (var i = 0; i < nodes.length; i++)
              if (!children.contains(i)) i,
          ],
        },
      ],
      'nodes': nodes,
      'meshes': [mesh(1), mesh(2), if (brokenMesh) mesh(3)],
      'accessors': [
        {'bufferView': 0, 'componentType': 5126, 'count': 4, 'type': 'VEC3'},
        for (final (offset, count) in [(0, 12), (0, 3), (24, 3)])
          {
            'bufferView': 1,
            'byteOffset': offset,
            'componentType': 5123,
            'count': count,
            'type': 'SCALAR',
          },
      ],
      'bufferViews': [
        {'buffer': 0, 'byteOffset': 0, 'byteLength': 48},
        {'buffer': 0, 'byteOffset': 48, 'byteLength': 30},
      ],
      'buffers': [
        {
          'byteLength': _buffer.length,
          'uri':
              'data:application/octet-stream;base64,${base64Encode(_buffer)}',
        },
      ],
    }),
  );
}

_Json _physics(_Json body) => {
  'extensions': {'OMI_physics_body': body},
};

_Json _collider(int shape) => _physics({
  'collider': {'shape': shape},
});

// Goes through the .fsceneb format, so the tests cover saving and loading too.
SceneDocument _import(Uint8List gltf) => readFsceneb(
  writeFsceneb(
    importGltfToSceneDocument(
      gltf,
      resolveUri: (uri) => fail('unexpected resource request: $uri'),
      onWarning: (warning) => fail('unexpected warning: $warning'),
    ),
  ),
);

List<ComponentSpec> _components(SceneDocument doc, String node, String type) =>
    [
      for (final component
          in doc.nodes.values.singleWhere((n) => n.name == node).components)
        if (component.type == type) component,
    ];

T _shape<T extends Shape>(SceneDocument doc, String node) =>
    decodePhysicsShape(
          _components(doc, node, 'collider').single.properties['shape'],
          doc,
        )!
        as T;

void main() {
  late List<String> logs;
  final defaultLog = sceneLog;
  setUp(() {
    logs = [];
    sceneLog = logs.add;
  });
  tearDown(() => sceneLog = defaultLog);

  _Json shape(String type, [_Json? values]) => {'type': type, type: ?values};

  test('imports every primitive with its spec defaults', () {
    final doc = _import(
      _gltf(
        required: true,
        shapes: [
          shape('box', {
            'size': [1, 2, 3],
          }),
          shape('sphere'),
          shape('capsule'),
          shape('cylinder'),
        ],
        nodes: [
          for (final (i, name) in ['box', 'sphere', 'capsule', 'cyl'].indexed)
            {'name': name, ..._collider(i)},
        ],
      ),
    );

    expect(_shape<BoxShape>(doc, 'box').halfExtents, Vector3(0.5, 1, 1.5));
    expect(_shape<SphereShape>(doc, 'sphere').radius, 0.5);
    expect(_shape<CapsuleShape>(doc, 'capsule').halfHeight, 0.5);
    expect(_shape<CylinderShape>(doc, 'cyl').halfHeight, 1);
    expect(_components(doc, 'box', 'rigidBody'), isEmpty);
    expect(logs, isEmpty);
  });

  test('tapered shapes become hulls', () {
    final doc = _import(
      _gltf(
        shapes: [
          shape('cylinder', {'radiusTop': 0, 'radiusBottom': 2, 'height': 4}),
          shape('capsule', {'radiusTop': 0.5, 'radiusBottom': 1, 'height': 2}),
        ],
        nodes: [
          {'name': 'cone', ..._collider(0)},
          {'name': 'pill', ..._collider(1)},
        ],
      ),
    );

    (double, double) extent(String node) {
      final points = _shape<ConvexHullShape>(doc, node).points;
      final y = [for (var i = 1; i < points.length; i += 3) points[i]];
      return (y.reduce(math.min), y.reduce(math.max));
    }

    expect(extent('cone'), (-2, 2));
    expect(extent('pill'), (-2, 1.5));
    // 16 segments is too many for box3d.
    expect(
      _shape<ConvexHullShape>(doc, 'pill').points.length,
      lessThanOrEqualTo(2 * 5 * 14 * 3),
    );
  });

  test('descendant shapes join the nearest body with their offset', () {
    final doc = _import(
      _gltf(
        shapes: [shape('box')],
        nodes: [
          {
            'name': 'car',
            'translation': [10, 0, 0],
            'children': [1, 3],
            ..._physics({
              'motion': {'type': 'dynamic', 'mass': 5, 'gravityFactor': 0},
            }),
          },
          {
            'name': 'group',
            'translation': [0, 2, 0],
            'children': [2],
          },
          {
            'name': 'hull',
            'translation': [0, 0, 3],
            ..._collider(0),
          },
          {
            'name': 'door',
            ..._physics({
              'motion': {'type': 'kinematic'},
              'trigger': {'shape': 0},
            }),
          },
        ],
      ),
    );

    final body = _components(doc, 'car', 'rigidBody').single.properties;
    expect((body['type'] as StringValue).value, 'dynamic');
    expect((body['mass'] as DoubleValue).value, 5);
    expect((body['useGravity'] as BoolValue).value, isFalse);
    final collider = _components(doc, 'car', 'collider').single.properties;
    expect(
      (collider['localPose'] as Matrix4Value).value.getTranslation(),
      Vector3(0, 2, 3),
    );
    expect(_components(doc, 'hull', 'collider'), isEmpty);

    final door = _components(doc, 'door', 'collider').single.properties;
    expect((door['isTrigger'] as BoolValue).value, isTrue);
    expect(door, isNot(contains('localPose')));
  });

  test('bakes scale, keeping mirrored triangles facing out', () {
    final doc = _import(
      _gltf(
        shapes: [
          shape('sphere'),
          shape('trimesh', {'mesh': 0}),
        ],
        nodes: [
          {
            'name': 'scaled',
            'scale': [2, 4, 2],
            'children': [1],
          },
          {'name': 'ball', ..._collider(0)},
          {
            'name': 'mirror',
            'scale': [-2, 1, 1],
            ..._collider(1),
          },
        ],
      ),
    );

    expect(_shape<SphereShape>(doc, 'ball').radius, 2);
    final mesh = _shape<TriMeshShape>(doc, 'mirror');
    Vector3 v(int i) => Vector3.array(mesh.vertices, mesh.indices[i] * 3);
    var volume = 0.0;
    for (var i = 0; i < mesh.indices.length; i += 3) {
      volume += v(i).dot(v(i + 1).cross(v(i + 2))) / 6;
    }
    expect(volume, closeTo(2 / 6, 1e-6));
  });

  test('a rotated and scaled collider is hit where it is drawn', () {
    final doc = _import(
      _gltf(
        shapes: [
          shape('box', {
            'size': [2, 0.2, 0.2],
          }),
        ],
        nodes: [
          {
            'name': 'beam',
            'translation': [5, 0, 0],
            'rotation': [0, 0, math.sin(math.pi / 8), math.cos(math.pi / 8)],
            'scale': [4, 4, 4],
            ..._collider(0),
          },
        ],
      ),
    );
    final world = PhysicsWorld(BasicSimulation());
    final root = Node()..addComponent(world);
    world.mount();
    final scene = realizeScene(doc);
    root.add(scene);
    scene.getChildByName('beam')!.getComponent<Collider>()!.mount();

    final tip = Vector3(5 + 3.5 * math.sqrt1_2, 3.5 * math.sqrt1_2, 0);
    final hit = world.raycast(
      Ray.originDirection(tip + Vector3(0, 0, 5), Vector3(0, 0, -1)),
    );
    expect(hit?.node.name, 'beam');
  });

  test('maps materials and reports what it cannot store', () {
    final doc = _import(
      _gltf(
        shapes: [shape('box')],
        document: {
          'physicsMaterials': [
            {
              'dynamicFriction': 0.25,
              'restitution': 0.75,
              'frictionCombine': 'minimum',
              'staticFriction': 0.5,
            },
          ],
          'collisionFilters': [<String, Object?>{}],
        },
        nodes: [
          {
            'name': 'ice',
            ..._physics({
              'motion': {
                'type': 'dynamic',
                'linearVelocity': [1, 0, 0],
              },
              'collider': {
                'shape': 0,
                'physicsMaterial': 0,
                'collisionFilter': 0,
              },
            }),
          },
        ],
      ),
    );

    final material =
        (_components(doc, 'ice', 'collider').single.properties['material']
                as MapValue)
            .values;
    expect((material['friction'] as DoubleValue).value, 0.25);
    expect((material['restitution'] as DoubleValue).value, 0.75);
    expect((material['frictionCombine'] as StringValue).value, 'min');
    expect(logs, [
      contains('staticFriction'),
      contains('linearVelocity'),
      contains('collisionFilter'),
    ]);
  });

  test('a scaled dynamic body is reported', () {
    _Json body(String name, String type, double scale) => {
      'name': name,
      'scale': [scale, scale, scale],
      ..._physics({
        'motion': {'type': type},
        'collider': {'shape': 0},
      }),
    };
    _import(
      _gltf(
        shapes: [shape('box')],
        nodes: [
          body('crate', 'dynamic', 2),
          body('floor', 'static', 2),
          body('ball', 'dynamic', 1),
        ],
      ),
    );

    expect(logs, [allOf(contains('"crate"'), contains('scaled'))]);
  });

  test('name markers make trimeshes, and -colonly leaves the render tree', () {
    final doc = _import(
      _gltf(
        shapes: [shape('sphere')],
        nodes: [
          {'name': 'Rock-col', 'mesh': 0},
          {'name': 'Wall-colonly.001', 'mesh': 0},
          {'name': 'Both-col', 'mesh': 0, ..._collider(0)},
          {'name': 'Protocol', 'mesh': 0},
        ],
      ),
    );

    expect(_shape<TriMeshShape>(doc, 'Rock-col').vertices, hasLength(12));
    expect(_components(doc, 'Rock-col', 'mesh'), hasLength(1));
    _shape<TriMeshShape>(doc, 'Wall-colonly.001');
    expect(_components(doc, 'Wall-colonly.001', 'mesh'), isEmpty);
    _shape<SphereShape>(doc, 'Both-col');
    expect(_components(doc, 'Protocol', 'collider'), isEmpty);
  });

  test('convex name markers make hulls', () {
    final doc = _import(
      _gltf(
        nodes: [
          {'name': 'Crate-convcol', 'mesh': 0},
          {'name': 'Ramp-convcolonly', 'mesh': 0},
        ],
      ),
    );

    expect(_shape<ConvexHullShape>(doc, 'Crate-convcol').points, hasLength(12));
    expect(_components(doc, 'Crate-convcol', 'mesh'), hasLength(1));
    _shape<ConvexHullShape>(doc, 'Ramp-convcolonly');
    expect(_components(doc, 'Ramp-convcolonly', 'mesh'), isEmpty);
  });

  test('name markers match in any letter case', () {
    final doc = _import(
      _gltf(
        nodes: [
          {'name': 'Rock-COL', 'mesh': 0},
          {'name': 'Wall-ColOnly', 'mesh': 0},
          {'name': 'Crate-ConvCol.002', 'mesh': 0},
        ],
      ),
    );

    _shape<TriMeshShape>(doc, 'Rock-COL');
    expect(_components(doc, 'Rock-COL', 'mesh'), hasLength(1));
    _shape<TriMeshShape>(doc, 'Wall-ColOnly');
    expect(_components(doc, 'Wall-ColOnly', 'mesh'), isEmpty);
    _shape<ConvexHullShape>(doc, 'Crate-ConvCol.002');
  });

  test('collision meshes share payloads and store no render geometry', () {
    final doc = _import(
      _gltf(
        shapes: [
          shape('convex', {'mesh': 0}),
        ],
        nodes: [
          for (var i = 0; i < 3; i++)
            {
              'name': 'c$i',
              'rotation': [0, math.sin(i / 2), 0, math.cos(i / 2)],
              ..._collider(0),
            },
        ],
      ),
    );

    final hull = {
      for (var i = 0; i < 3; i++)
        ((_components(doc, 'c$i', 'collider').single.properties['shape']
                        as MapValue)
                    .values['points']
                as StringValue)
            .value,
    };
    expect(hull, hasLength(1));
    // Only mesh 1 is left, and nothing uses it.
    expect(doc.resources.values.whereType<GeometryResource>(), hasLength(1));
  });

  test('small scales that differ keep their own collision mesh', () {
    final doc = _import(
      _gltf(
        shapes: [
          shape('trimesh', {'mesh': 0}),
        ],
        nodes: [
          for (final scale in [0.001, 0.001002])
            {
              'name': '$scale',
              'scale': [scale, scale, scale],
              ..._collider(0),
            },
        ],
      ),
    );

    double size(String node) =>
        _shape<TriMeshShape>(doc, node).vertices.reduce(math.max);
    expect(size('0.001'), closeTo(0.001, 1e-7));
    expect(size('0.001002'), closeTo(0.001002, 1e-7));
  });

  test('unusable input is skipped with a reason, never thrown', () {
    final doc = _import(
      _gltf(
        brokenMesh: true,
        shapes: [
          shape('box', {
            'size': [1, -1, 1],
          }),
          shape('box', {'size': 'big'}),
          shape('torus'),
          shape('convex', {'mesh': 1}),
          shape('trimesh', {'mesh': 2}),
          shape('trimesh', {'mesh': 99}),
          shape('trimesh'),
          'nonsense',
          shape('sphere'),
          shape('cylinder', {'radiusTop': 'wide'}),
          shape('capsule', {'height': 1e60}),
          shape('convex', {'mesh': 0}),
        ],
        nodes: [
          for (var i = 0; i < 8; i++) {'name': 'bad$i', ..._collider(i)},
          {'name': 'nan', ..._collider(9)},
          {'name': 'huge', ..._collider(10)},
          {
            'name': 'needle',
            'scale': [1, 0.0002, 0.0002],
            ..._physics({
              'collider': {'shape': 11},
            }),
          },
          {'name': 'missing', ..._collider(50)},
          {
            'name': 'flat',
            'scale': [1, 0, 1],
            ..._collider(8),
          },
          {
            'name': 'odd',
            ..._physics({'motion': 3, 'collider': [], 'trigger': 'x'}),
          },
          {
            'name': 'typeless',
            ..._physics({
              'motion': <String, Object?>{},
              'collider': {'shape': 8},
            }),
          },
        ],
      ),
    );

    final colliders = [
      for (final node in doc.nodes.values)
        for (final c in node.components)
          if (c.type == 'collider') node.name,
    ];
    expect(colliders, ['typeless']);
    expect(logs, hasLength(14));
  });

  test('the runtime importer says it leaves collision out', () async {
    final warnings = <String>[];
    await importGltf(
      _gltf(
        shapes: [shape('box')],
        nodes: [
          {'name': 'box', ..._collider(0)},
        ],
      ),
      resolveUri: (uri) async => fail('unexpected resource request: $uri'),
      onWarning: (warning) => warnings.add(warning.message),
    );
    expect(warnings, [contains('OMI_physics_body')]);
  });

  test('the runtime importer says it ignores name markers', () async {
    final warnings = <String>[];
    await importGltf(
      _gltf(
        // Lines are skipped before the upload, so this needs no GPU.
        mode: 1,
        nodes: [
          {'name': 'Rock-colonly', 'mesh': 0},
        ],
      ),
      resolveUri: (uri) async => fail('unexpected resource request: $uri'),
      onWarning: (warning) => warnings.add(warning.message),
    );
    expect(warnings, [contains('name markers')]);
  });
}

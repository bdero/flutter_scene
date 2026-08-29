// The terrain document commands: creating terrain and committing stroke
// data, with undo restoring the ground exactly.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:scene/scene.dart' hide NodeChange;
import 'package:test/test.dart';

const _resolution = 5;
const _count = _resolution * _resolution;

String heightsBase64(double fill) => base64Encode(
  Uint8List.view(Float32List.fromList(List.filled(_count, fill)).buffer),
);

String controlBase64(int fill) => base64Encode(
  Uint8List.view((Uint32List(_count)..fillRange(0, _count, fill)).buffer),
);

ComponentSpec terrainOf(SceneDocument doc, LocalId nodeId) =>
    doc.nodes[nodeId]!.components.firstWhere((c) => c.type == 'terrain');

List<MapValue> regionsOf(SceneDocument doc, LocalId nodeId) => [
  for (final v
      in (terrainOf(doc, nodeId).properties['regions']! as ListValue).values)
    v as MapValue,
];

Float32List regionHeights(SceneDocument doc, LocalId nodeId, int index) {
  final token =
      (regionsOf(doc, nodeId)[index].values['heights']! as StringValue).value;
  final bytes = doc.payload(LocalId.parse(token))!.bytes!;
  final copy = Uint8List.fromList(bytes);
  return copy.buffer.asFloat32List(0, _count);
}

void main() {
  late EditorSession session;
  late LocalId terrainNode;

  setUp(() {
    session = EditorSession.empty();
    session.run('createTerrain', {'resolution': _resolution, 'regionSize': 4});
    terrainNode = session.document.roots.single;
  });

  group('createTerrain', () {
    test('creates a node with one flat starter region and its payloads', () {
      final regions = regionsOf(session.document, terrainNode);
      expect(regions, hasLength(1));
      expect(session.document.payloads, hasLength(2));
      expect(
        regionHeights(session.document, terrainNode, 0),
        everyElement(0.0),
      );
      expect(session.document.nodes[terrainNode]!.name, 'Terrain');
    });

    test('rejects a resolution off the power-of-two-plus-one grid', () {
      expect(
        () => session.run('createTerrain', {'resolution': 100}),
        throwsA(isA<CommandException>()),
      );
    });

    test('undo removes the node and both payloads', () {
      session.undo();
      expect(session.document.roots, isEmpty);
      expect(session.document.payloads, isEmpty);
    });
  });

  group('setTerrainRegions', () {
    test('replaces an existing region in place, spec untouched', () {
      final specBefore = terrainOf(session.document, terrainNode);
      final tx = session.run('setTerrainRegions', {
        'nodeId': terrainNode.toToken(),
        'regions': {
          '0,0': {'heights': heightsBase64(2), 'control': controlBase64(7)},
        },
      });
      // Two payload records, no component-list record.
      expect(tx.records, hasLength(2));
      expect(tx.records.every((r) => r.slot == ChangeSlot.poolPayload), isTrue);
      expect(terrainOf(session.document, terrainNode), same(specBefore));
      expect(
        regionHeights(session.document, terrainNode, 0),
        everyElement(2.0),
      );
      expect(session.document.payloads, hasLength(2));
    });

    test('adds a new region with fresh payloads and updates the spec', () {
      session.run('setTerrainRegions', {
        'nodeId': terrainNode.toToken(),
        'regions': {
          '1,0': {'heights': heightsBase64(3), 'control': controlBase64(0)},
        },
      });
      expect(regionsOf(session.document, terrainNode), hasLength(2));
      expect(session.document.payloads, hasLength(4));
      expect(
        regionHeights(session.document, terrainNode, 1),
        everyElement(3.0),
      );
    });

    test('removes a region and its payloads', () {
      session.run('setTerrainRegions', {
        'nodeId': terrainNode.toToken(),
        'regions': {'0,0': null},
      });
      expect(regionsOf(session.document, terrainNode), isEmpty);
      expect(session.document.payloads, isEmpty);
    });

    test('undo restores the ground exactly as it was before the stroke', () {
      session.run('setTerrainRegions', {
        'nodeId': terrainNode.toToken(),
        'regions': {
          '0,0': {'heights': heightsBase64(1), 'control': controlBase64(0)},
        },
      });
      session.run('setTerrainRegions', {
        'nodeId': terrainNode.toToken(),
        'regions': {
          '0,0': {'heights': heightsBase64(9), 'control': controlBase64(0)},
        },
      });
      session.undo();
      expect(
        regionHeights(session.document, terrainNode, 0),
        everyElement(1.0),
      );
      session.undo();
      expect(
        regionHeights(session.document, terrainNode, 0),
        everyElement(0.0),
      );
    });

    test('refuses byte counts that do not match the grid', () {
      expect(
        () => session.run('setTerrainRegions', {
          'nodeId': terrainNode.toToken(),
          'regions': {
            '0,0': {
              'heights': base64Encode(Uint8List(8)),
              'control': controlBase64(0),
            },
          },
        }),
        throwsA(isA<CommandException>()),
      );
    });

    test('refuses a node without a terrain component', () {
      session.run('createNode', {'name': 'bare'});
      final bare = session.document.roots.last;
      expect(
        () => session.run('setTerrainRegions', {
          'nodeId': bare.toToken(),
          'regions': {'0,0': null},
        }),
        throwsA(isA<CommandException>()),
      );
    });
  });
}

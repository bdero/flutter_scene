// The document-side terrain brush command, the agent sculpting path. Fully
// GPU-free: the realized terrain is never attached to a live scene.
import 'dart:typed_data';

import 'package:flutter_scene_editor/src/terrain/terrain_doc_commands.dart';
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart' hide NodeChange;

void main() {
  late EditorSession session;
  late LocalId terrainNode;

  setUp(() {
    session = EditorSession.empty();
    registerTerrainEditorCommands(session.registry);
    session.run('createTerrain', {'resolution': 17, 'regionSize': 16});
    terrainNode = session.document.roots.single;
  });

  Float32List heights() {
    final spec = session.document.nodes[terrainNode]!.components.firstWhere(
      (c) => c.type == 'terrain',
    );
    final regions = spec.properties['regions']! as ListValue;
    final token =
        ((regions.values.first as MapValue).values['heights']! as StringValue)
            .value;
    final bytes = session.document.payload(LocalId.parse(token))!.bytes!;
    final copy = Uint8List.fromList(bytes);
    return copy.buffer.asFloat32List(0, 17 * 17);
  }

  test('a raise stroke lifts the document ground and undo restores it', () {
    final tx = session.run('terrainBrushStroke', {
      'nodeId': terrainNode.toToken(),
      'mode': 'raise',
      'x': 8.0,
      'z': 8.0,
      'radius': 4.0,
      'strength': 2.0,
    });
    // One touched region, so exactly its two payload records.
    expect(tx.records, hasLength(2));
    expect(heights().reduce((a, b) => a > b ? a : b), closeTo(2, 1e-5));
    session.undo();
    expect(heights(), everyElement(0.0));
  });

  test('a stroke off the terrain is a no-op transaction', () {
    final tx = session.run('terrainBrushStroke', {
      'nodeId': terrainNode.toToken(),
      'mode': 'raise',
      'x': 500.0,
      'z': 500.0,
      'radius': 2.0,
    });
    expect(tx.records, isEmpty);
  });

  test('paint mode needs a layer and an unknown mode is refused', () {
    expect(
      () => session.run('terrainBrushStroke', {
        'nodeId': terrainNode.toToken(),
        'mode': 'paint',
        'x': 8.0,
        'z': 8.0,
        'radius': 3.0,
      }),
      throwsA(isA<CommandException>()),
    );
    expect(
      () => session.run('terrainBrushStroke', {
        'nodeId': terrainNode.toToken(),
        'mode': 'meteor',
        'x': 8.0,
        'z': 8.0,
        'radius': 3.0,
      }),
      throwsA(isA<CommandException>()),
    );
  });
}

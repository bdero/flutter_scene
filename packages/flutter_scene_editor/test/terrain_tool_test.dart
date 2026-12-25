// The terrain tool's state and stroke bookkeeping. The viewport wiring and
// the live terrain need a GPU; these are the parts that do not.
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_editor/src/terrain/terrain_tool.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('the tool controller', () {
    test('starts disarmed in raise mode', () {
      final tool = TerrainToolController();
      expect(tool.active, isFalse);
      expect(tool.mode, TerrainToolMode.raise);
    });

    test('notifies on real changes only', () {
      final tool = TerrainToolController();
      var notifications = 0;
      tool.addListener(() => notifications++);
      tool.active = true;
      tool.active = true;
      expect(notifications, 1);
      tool.mode = TerrainToolMode.paint;
      tool.mode = TerrainToolMode.paint;
      expect(notifications, 2);
    });

    test('builds the engine brush from its settings', () {
      final tool = TerrainToolController()
        ..mode = TerrainToolMode.flatten
        ..radius = 12
        ..strength = 3
        ..falloff = 0.25
        ..profile = TerrainFalloffProfile.linear
        ..minSlopeDegrees = 20;
      final brush = tool.brush(flattenTarget: 5);
      expect(brush.kind, TerrainBrushKind.flatten);
      expect(brush.radius, 12);
      expect(brush.strength, 3);
      expect(brush.falloff, 0.25);
      expect(brush.profile, TerrainFalloffProfile.linear);
      expect(brush.targetHeight, 5);
      expect(brush.minSlopeDegrees, 20);
    });

    test('the alt modifier turns raise into dig', () {
      final tool = TerrainToolController()..strength = 4;
      expect(tool.brush(inverted: true).strength, -4);
      tool.mode = TerrainToolMode.smooth;
      expect(tool.brush(inverted: true).strength, 4, reason: 'raise only');
    });

    test('the radius clamps to sane bounds', () {
      final tool = TerrainToolController()..radius = 0;
      expect(tool.radius, greaterThan(0));
      tool.radius = 10000;
      expect(tool.radius, lessThanOrEqualTo(256));
    });
  });

  group('finding a target', () {
    test('a bare node is not a terrain target', () {
      expect(terrainOf(Node(name: 'bare')), isNull);
      expect(terrainOf(null), isNull);
    });
  });
}

// ignore_for_file: implementation_imports
import 'package:flutter/scheduler.dart';
import 'package:flutter_scene/canvas.dart';
import 'package:scene_world_3d/src/canvas/canvas_order.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(DebugDraw2D.clear);

  test('debug drawing is a view over every layer', () {
    final registry = CanvasRegistry();
    expect(registry.isEmpty, isTrue);
    expect(registry.hasOverlayContent, isFalse);
    expect(registry.layersInDrawOrder(), isEmpty);

    DebugDraw2D.line(Vector2.zero(), Vector2(1, 1));
    DebugDraw2D.circle(Vector2(2, 0), 0.5);
    DebugDraw2D.box(Vector2(1, 1), Vector2(-1, -1), filled: true);
    expect(registry.isEmpty, isFalse);
    expect(registry.hasOverlayContent, isTrue);
    final views = registry.layersInDrawOrder();
    expect(views, hasLength(1));
    final view = views.single;
    expect(view.debug, isTrue);
    expect(view.space, CanvasSpace.overlay);
    expect(identical(view.records, DebugDraw2D.records), isTrue);
    // Collecting leaves the drawn records as they are.
    view.collectRecords();
    expect(view.records.slotCount, greaterThan(0));
  });

  testWidgets('it clears after the frame it was drawn for', (tester) async {
    DebugDraw2D.line(Vector2.zero(), Vector2(1, 0));
    expect(DebugDraw2D.isEmpty, isFalse);
    SchedulerBinding.instance.scheduleFrame();
    await tester.pump();
    expect(DebugDraw2D.isEmpty, isTrue);
  });

  test('pooled views drawn after debug drawing are not debug', () {
    final registry = CanvasRegistry();
    DebugDraw2D.circle(Vector2.zero(), 1, filled: true);
    expect(registry.layersInDrawOrder().single.debug, isTrue);
    DebugDraw2D.clear();
    final layer = CanvasLayer();
    registry.layers.add(layer);
    // The layer is unmounted, so it is left out, and nothing is debug.
    expect(registry.layersInDrawOrder().every((v) => !v.debug), isTrue);
  });

  test('the box takes its corners in either order', () {
    DebugDraw2D.box(Vector2(3, 4), Vector2(1, 2), filled: true);
    final d = DebugDraw2D.records.data;
    // One rect shape from (1, 2) to (3, 4): its center and half extents.
    expect(DebugDraw2D.records.slotCount, 2);
    expect(d.sublist(12, 16), [2, 3, 1, 1]);
  });
}

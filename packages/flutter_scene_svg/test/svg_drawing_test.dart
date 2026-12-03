// In-repo tests read the records the drawing writes.
// ignore_for_file: invalid_use_of_internal_member

import 'dart:ui' as ui;

import 'package:flutter_scene/canvas.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/quad_records.dart';
import 'package:flutter_scene_svg/flutter_scene_svg.dart';
// ignore: implementation_imports
import 'package:flutter_scene_svg/src/asset_keys.dart';
import 'package:flutter_scene_svg/svg_parser.dart';
import 'package:flutter_test/flutter_test.dart';

Future<DrawList2D> _drawn(String svg) async {
  final drawing = await parseSvg(svg);
  return DrawList2D()..drawSvg(drawing);
}

extension on DrawList2D {
  void drawSvg(SvgDrawing drawing) => drawing.draw(this);
}

List<CanvasRun> _runs(DrawList2D list) => [
  for (var r = 0; r < list.records.runCount; r++) list.records.run(r),
];

int _shapeType(DrawList2D list, int slot) =>
    list.records.data[slot * kQuadRecordFloats + 7].toInt();

void main() {
  test('takes its size from the view box', () async {
    final drawing = await parseSvg(
      '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="30" '
      'viewBox="0 0 40 30"><rect width="10" height="10"/></svg>',
    );
    expect(drawing.size, const ui.Size(40, 30));
    expect(drawing.unsupported, isEmpty);
  });

  test('fills a rect as a rect in its fill color', () async {
    final list = await _drawn(
      '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">'
      '<rect x="2" y="4" width="10" height="6" fill="#ff8000"/></svg>',
    );
    // One analytic rect, as Flutter's display list draws a rect path.
    expect(list.length, 1);
    expect(_shapeType(list, 0), CanvasShapeType.rect.index);
    final d = list.records.data;
    // The straight-alpha color.
    expect(d[8], closeTo(1, 1e-6));
    expect(d[9], closeTo(0x80 / 255, 1e-6));
    expect(list.records.layerBounds(), (2, 4, 12, 10));
  });

  test('strokes as a strip clipped to the view box', () async {
    final list = await _drawn(
      '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">'
      '<path d="M2 2 L18 18 L18 4" fill="none" stroke="black" '
      'stroke-width="2"/></svg>',
    );
    expect(list.length, greaterThan(1));
    final run = _runs(list).first;
    expect(run.hasScissor, isTrue);
    expect([run.scissorLeft, run.scissorTop, run.scissorRight], [0, 0, 20]);
  });

  test('fills with a gradient through gradient triangles', () async {
    final list = await _drawn(
      '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">'
      '<defs><radialGradient id="g" cx="0.3" cy="0.3" r="0.6" fx="0.2" '
      'fy="0.2"><stop offset="0" stop-color="red"/>'
      '<stop offset="1" stop-color="blue"/></radialGradient></defs>'
      '<rect width="20" height="10" fill="url(#g)"/></svg>',
    );
    final run = _runs(list).single;
    expect(run.kind, CanvasRecordKind.shape);
    expect(run.count, 2);
    expect(_shapeType(list, 0), CanvasShapeType.gradientTriangle.index);
    // A focal radial gradient.
    expect(list.records.data[24], 3);
  });

  test('clips through the stencil and lifts the clip after', () async {
    final list = await _drawn(
      '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">'
      '<defs><clipPath id="c"><circle cx="10" cy="10" r="5"/></clipPath>'
      '</defs><rect width="20" height="20" clip-path="url(#c)"/></svg>',
    );
    expect(list.records.needsStencil, isTrue);
    final writes = [for (final r in _runs(list)) r.clipWrite];
    expect(writes.first, 1);
    expect(writes.last, -1);
    expect(list.records.clipLevel, 0);
  });

  test('draws a translucent group through a layer', () async {
    final list = await _drawn(
      '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">'
      '<g opacity="0.5"><rect width="10" height="10"/>'
      '<rect x="5" y="5" width="10" height="10"/></g></svg>',
    );
    // With no GPU the layer stands in unlayered, at the group's opacity,
    // which the format keeps as an 8-bit alpha: two analytic rects in
    // straight alpha.
    expect(list.provisional, isTrue);
    expect(list.length, 2);
    expect(list.records.data[11], closeTo(127 / 255, 1e-6));
  });

  test('repeats a pattern tile across the path it fills', () async {
    final list = await _drawn(
      '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">'
      '<defs><pattern id="p" width="10" height="10" '
      'patternUnits="userSpaceOnUse"><rect width="5" height="5"/></pattern>'
      '</defs><rect width="40" height="20" fill="url(#p)"/></svg>',
    );
    // Eight tiles of one rect each, inside a raised and lowered clip.
    final drawn = _runs(list).where((r) => r.clipWrite == 0);
    expect(drawn.fold<int>(0, (n, r) => n + r.count), 8);
  });

  test('names what it does not draw', () async {
    final drawing = await parseSvg(
      '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">'
      '<text x="2" y="12">Hi</text>'
      '<rect width="5" height="5" style="mix-blend-mode: multiply"/></svg>',
    );
    DrawList2D().drawSvg(drawing);
    expect(drawing.unsupported, contains('text'));
  });

  test('the hook and loader agree on a source\'s compiled key', () {
    expect(
      compiledSvgAssetKey('assets/icons/logo.svg'),
      'flutter_scene_svg_generated/assets__icons__logo.svg.vec',
    );
  });

  group('Svg2D', () {
    late SvgDrawing drawing;
    setUpAll(() async {
      drawing = await parseSvg(
        '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">'
        '<rect width="40" height="20"/></svg>',
      );
    });

    test('keeps the aspect ratio when one side is given', () {
      expect(Svg2D(drawing).displaySize, const ui.Size(40, 20));
      expect(Svg2D(drawing, width: 80).displaySize, const ui.Size(80, 40));
      expect(Svg2D(drawing, height: 10).displaySize, const ui.Size(20, 10));
      expect(
        Svg2D(drawing, width: 10, height: 10).displaySize,
        const ui.Size(10, 10),
      );
    });

    test('places its anchor at the origin', () {
      final list = DrawList2D();
      Svg2D(drawing, width: 80).draw(list);
      // The anchor is the center: (-40, -20) to (40, 20).
      expect(list.records.layerBounds(), (-40, -20, 40, 20));
    });
  });
}

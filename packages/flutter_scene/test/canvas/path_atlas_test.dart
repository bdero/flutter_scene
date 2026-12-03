import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scene_world_3d/src/canvas/path_atlas.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/base/geometry.dart' show Rect2D;

void main() {
  Float64List rect(double l, double t, double r, double b) =>
      Float64List.fromList([l, t, r, t, r, b, l, b]);

  test('a rect rasterizes with exact edge coverage', () {
    final atlas = PathAtlas.forTest();
    final path = ui.Path();
    // From 10.25 to 20.5 across, 4 to 8 down.
    final entry = atlas.lookup(
      path,
      'fill',
      1,
      () => [rect(10.25, 4, 20.5, 8)],
      evenOdd: false,
    )!;
    // A pixel of margin around whole pixels: 9 to 22 across, 3 to 9 down.
    expect(entry.bounds, const Rect2D.fromLTRB(9, 3, 22, 9));
    int at(double x, double y) => entry.page.coverageAt(
      entry.x + (x - entry.bounds.left).toInt(),
      entry.y + (y - entry.bounds.top).toInt(),
    );
    expect(at(15, 5), 255);
    expect(at(10, 5), (0.75 * 255).round());
    expect(at(20, 5), (0.5 * 255).round());
    expect(at(9, 5), 0);
    expect(at(15, 8), 0);
  });

  test('even-odd leaves overlaps empty and non-zero fills them', () {
    final atlas = PathAtlas.forTest();
    final outline = [rect(0, 0, 10, 10), rect(2, 2, 8, 8)];
    final path = ui.Path();
    final nonZero = atlas.lookup(path, 'a', 1, () => outline, evenOdd: false)!;
    final evenOdd = atlas.lookup(path, 'a', 1, () => outline, evenOdd: true)!;
    int center(AtlasPath e) => e.page.coverageAt(e.x + 6, e.y + 6);
    expect(center(nonZero), 255);
    expect(center(evenOdd), 0);
  });

  test('a second lookup reuses the raster', () {
    final atlas = PathAtlas.forTest();
    final path = ui.Path();
    var calls = 0;
    List<Float64List> outline() {
      calls++;
      return [rect(0, 0, 4, 4)];
    }

    final first = atlas.lookup(path, 'fill', 2, outline, evenOdd: false);
    final again = atlas.lookup(path, 'fill', 2, outline, evenOdd: false);
    expect(identical(first, again), isTrue);
    expect(calls, 1);
    atlas.lookup(path, 'fill', 4, outline, evenOdd: false);
    expect(calls, 2);
  });

  test('uploads send the page once, then only new rects', () {
    final atlas = PathAtlas.forTest();
    final first = atlas.lookup(
      ui.Path(),
      'fill',
      1,
      () => [rect(0, 0, 10, 4)],
      evenOdd: false,
    )!;
    final upload = first.page.upload;
    expect(upload.pendingBytes, kPathAtlasPageSize * kPathAtlasPageSize * 4);
    upload.stage(
      Uint8List(upload.pendingBytes),
      Uint8List(upload.pendingBytes),
      0,
      (_, _, _, _, _, _) {},
    );
    expect(upload.pendingBytes, 0);

    final second = atlas.lookup(
      ui.Path(),
      'fill',
      1,
      () => [rect(0, 0, 6, 2)],
      evenOdd: false,
    )!;
    expect(second.page, first.page);
    expect(upload.pendingBytes, second.width * second.height * 4);
  });
}

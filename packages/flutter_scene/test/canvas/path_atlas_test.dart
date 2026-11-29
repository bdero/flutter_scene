import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/src/canvas/path_atlas.dart';
import 'package:flutter_test/flutter_test.dart';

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
    expect(entry.bounds, const ui.Rect.fromLTRB(9, 3, 22, 9));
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
    final page = first.page;
    expect(
      page.pendingUploadBytes,
      kPathAtlasPageSize * kPathAtlasPageSize * 4,
    );
    final copies = <List<int>>[];
    void copy(int offset, int length, int x, int y, int w, int h) =>
        copies.add([offset, length, x, y, w, h]);
    var staging = Uint8List(page.pendingUploadBytes);
    page.stage(staging, 0, copy);
    expect(copies.single.sublist(2), [
      0,
      0,
      kPathAtlasPageSize,
      kPathAtlasPageSize,
    ]);
    expect(page.pendingUploadBytes, 0);

    final second = atlas.lookup(
      ui.Path(),
      'fill',
      1,
      () => [rect(0, 0, 6, 2)],
      evenOdd: false,
    )!;
    expect(second.page, page);
    final bytes = second.width * second.height * 4;
    expect(page.pendingUploadBytes, bytes);
    copies.clear();
    staging = Uint8List(bytes + 8);
    expect(page.stage(staging, 8, copy), 8 + bytes);
    expect(copies.single, [
      8,
      bytes,
      second.x,
      second.y,
      second.width,
      second.height,
    ]);
    // Rows land packed tight, each from its place on the page.
    for (var row = 0; row < second.height; row++) {
      for (var col = 0; col < second.width; col++) {
        expect(
          staging[8 + (row * second.width + col) * 4 + 3],
          page.coverageAt(second.x + col, second.y + row),
        );
      }
    }
  });
}

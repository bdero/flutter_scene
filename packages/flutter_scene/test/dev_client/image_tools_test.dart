@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scene_3d/src/dev_client/errors.dart';
import 'package:scene_3d/src/dev_client/image_tools.dart';

import 'fakes.dart';

List<int> rgb(img.Image image, int x, int y) {
  final p = image.getPixel(x, y);
  return [p.r.toInt(), p.g.toInt(), p.b.toInt()];
}

List<int> colorOf(int index) {
  final c = annotationColor(index);
  return [c.r.toInt(), c.g.toInt(), c.b.toInt()];
}

void main() {
  group('annotations', () {
    const gray = [120, 120, 120];
    const rim = [16, 16, 16];

    SnapshotAnnotation box(int id, double l, double t, double r, double b) =>
        SnapshotAnnotation(
          id: id,
          name: 'node$id',
          left: l,
          top: t,
          right: r,
          bottom: b,
        );

    test('read from a snapshot result, skipping malformed entries', () {
      final list = SnapshotAnnotation.listFromJson([
        {
          'id': 12,
          'name': 'Lamp',
          'box': [1, 2.5, 30, 40],
        },
        {
          'id': 13,
          'box': [1, 2, 3],
        },
        {
          'name': 'no id',
          'box': [1, 2, 3, 4],
        },
        'junk',
      ]);
      expect(list, hasLength(1));
      expect(list.single.id, 12);
      expect(list.single.name, 'Lamp');
      expect(list.single.top, 2.5);
      expect(SnapshotAnnotation.listFromJson(null), isEmpty);
    });

    test('nothing to draw returns the image untouched', () {
      final png = solidPng(40, 30);
      expect(identical(annotatePng(png, const []), png), isTrue);
    });

    test('draw the outline, its rim and a filled label', () {
      final png = solidPng(160, 120);
      final image = img.decodePng(annotatePng(png, [box(7, 40, 50, 100, 90)]))!;
      expect(image.width, 160);
      expect(image.height, 120);
      final color = colorOf(0);

      // The outline is two pixels thick, just inside the box.
      for (final (x, y) in [
        (40, 50),
        (41, 51),
        (99, 89),
        (98, 88),
        (70, 50),
        (40, 70),
        (99, 70),
        (70, 89),
      ]) {
        expect(rgb(image, x, y), color, reason: 'outline at $x,$y');
      }
      // A dark rim one pixel outside it.
      for (final (x, y) in [
        (39, 70),
        (100, 70),
        (70, 90),
        (39, 90),
        (100, 49),
      ]) {
        expect(rgb(image, x, y), rim, reason: 'rim at $x,$y');
      }
      // The inside and the far background are untouched.
      for (final (x, y) in [(42, 52), (70, 70), (97, 87), (5, 110), (150, 5)]) {
        expect(rgb(image, x, y), gray, reason: 'untouched at $x,$y');
      }

      // The label sits above the box, filled with the box color, with
      // glyph pixels in a contrasting color inside it.
      final labelHeight = img.arial14.lineHeight + 4;
      final top = 50 - labelHeight;
      expect(top, greaterThanOrEqualTo(0));
      expect(rgb(image, 40, top), color);
      expect(rgb(image, 40, 48), color);
      var fill = 0;
      var glyph = 0;
      for (var y = top; y < 49; y++) {
        for (var x = 40; x < 60; x++) {
          final pixel = rgb(image, x, y);
          if (pixel.toString() == color.toString()) {
            fill++;
          } else if (pixel.toString() != gray.toString()) {
            glyph++;
          }
        }
      }
      expect(fill, greaterThan(40));
      expect(glyph, greaterThan(8));
      expect(rgb(image, 40, top - 1), gray);
    });

    test('each box takes a different hue', () {
      final colors = {for (var i = 0; i < 8; i++) colorOf(i).toString()};
      expect(colors, hasLength(8));
      final image = img.decodePng(
        annotatePng(solidPng(200, 100), [
          box(1, 10, 40, 60, 90),
          box(2, 110, 40, 180, 90),
        ]),
      )!;
      expect(rgb(image, 10, 60), colorOf(0));
      expect(rgb(image, 110, 60), colorOf(1));
      expect(colorOf(0), isNot(colorOf(1)));
    });

    test('a box at the top edge keeps its label inside the image', () {
      final image = img.decodePng(
        annotatePng(solidPng(60, 60), [box(3, 0, 0, 60, 60)]),
      )!;
      final color = colorOf(0);
      // The label fill covers the corner the outline alone would not.
      expect(rgb(image, 3, 3), color);
      expect(rgb(image, 30, 30), [120, 120, 120]);
    });

    test('a box partly outside the image is clipped, not an error', () {
      final image = img.decodePng(
        annotatePng(solidPng(50, 50), [box(4, 30, 30, 90, 90)]),
      )!;
      expect(rgb(image, 30, 40), colorOf(0));
      expect(image.width, 50);
    });

    test('bytes that are not a PNG are bad data', () {
      expect(
        () => annotatePng(Uint8List.fromList([1, 2, 3]), [box(1, 0, 0, 2, 2)]),
        throwsA(
          isA<DevToolException>().having((e) => e.code, 'code', 'bad_data'),
        ),
      );
    });
  });

  group('diff', () {
    Uint8List withPatch(int width, int height, int l, int t, int r, int b) {
      final image = img.Image(width: width, height: height, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(120, 120, 120, 255));
      for (var y = t; y < b; y++) {
        for (var x = l; x < r; x++) {
          image.setPixelRgba(x, y, 130, 120, 120, 255);
        }
      }
      return img.encodePng(image);
    }

    test('equal images have no change and no box', () {
      final diff = diffPngs(solidPng(20, 10), solidPng(20, 10));
      expect(diff.changedPixels, 0);
      expect(diff.fraction, 0);
      expect(diff.box, isNull);
      expect(diff.totalPixels, 200);
      expect(diff.png, isNull);
    });

    test('reports the changed fraction and its bounding box', () {
      final diff = diffPngs(
        solidPng(20, 10),
        withPatch(20, 10, 4, 2, 9, 6),
        render: true,
      );
      expect(diff.changedPixels, 20);
      expect(diff.fraction, closeTo(0.1, 1e-9));
      expect(diff.box, [4, 2, 9, 6]);
      final rendered = img.decodePng(diff.png!)!;
      expect(rgb(rendered, 4, 2), [255, 0, 255]);
      expect(rgb(rendered, 8, 5), [255, 0, 255]);
      expect(rgb(rendered, 9, 5), isNot([255, 0, 255]));
      expect(rgb(rendered, 0, 0), [42, 42, 42]);
    });

    test('a tolerance ignores small channel differences', () {
      final a = solidPng(20, 10);
      final b = withPatch(20, 10, 4, 2, 9, 6);
      expect(diffPngs(a, b, tolerance: 9).changedPixels, 20);
      expect(diffPngs(a, b, tolerance: 10).changedPixels, 0);
    });

    test('refuses images of different sizes', () {
      expect(
        () => diffPngs(solidPng(20, 10), solidPng(10, 20)),
        throwsA(
          isA<DevToolException>()
              .having((e) => e.code, 'code', 'size_mismatch')
              .having((e) => e.exitCode, 'exitCode', 65)
              .having(
                (e) => e.message,
                'message',
                allOf(contains('20x10'), contains('10x20')),
              ),
        ),
      );
    });

    test('refuses bytes that are not a PNG', () {
      expect(
        () => diffPngs(solidPng(2, 2), Uint8List.fromList([9, 9, 9])),
        throwsA(
          isA<DevToolException>()
              .having((e) => e.code, 'code', 'bad_data')
              .having((e) => e.message, 'message', contains('second')),
        ),
      );
    });
  });
}

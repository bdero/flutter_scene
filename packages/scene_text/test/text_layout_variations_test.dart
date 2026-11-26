@TestOn('vm')
library;

import 'dart:io';

import 'package:scene_text/scene_text.dart';
import 'package:test/test.dart';

// A variable font with wght 100 to 900 (default 400) and opsz 8 to 72
// (default 12), from tool/make_layout_test_font.py. Its "a" is 500 units
// wide at the default, 600 at opsz 8, 400 at opsz 72, and 200 wider at wght
// 900; "b" is 400, 480, 320 and 100 wider; U+E000 is 600, 660 and 540.
final _opsz = File('test/fonts/scene_text_layout_opsz.ttf').readAsBytesSync();
final _static = File('test/fonts/scene_text_layout.ttf').readAsBytesSync();
const _family = 'Scene Layout Opsz';

final _fonts = FontCollection()..add(_opsz);

TextLayout _layout(
  String text,
  double size, {
  Map<String, double> variations = const {},
  bool opticalSizing = true,
  FontCollection? fonts,
  String family = _family,
}) => TextLayout(fonts ?? _fonts, [
  StyledText(
    text,
    TextRunStyle(
      family: family,
      size: size,
      variations: variations,
      opticalSizing: opticalSizing,
    ),
  ),
]);

// The advance of "a" in font units, from a line of one "a".
double _unitsOfA(TextLayout layout, double size) =>
    layout.lines.single.width / size * 1000;

void main() {
  group('optical sizing', () {
    test('sets the optical size axis at the run size', () {
      // Between the default and an end, gvar deltas interpolate and the
      // advance rounds to a whole unit: 500 - 100 * 4 / 60 is 493.
      for (final (size, units) in [
        (8.0, 600.0),
        (10.0, 550.0),
        (12.0, 500.0),
        (16.0, 493.0),
        (40.0, 453.0),
        (72.0, 400.0),
      ]) {
        expect(
          _unitsOfA(_layout('a', size), size),
          closeTo(units, 1e-9),
          reason: 'size $size',
        );
      }
    });

    test('clamps sizes outside the axis', () {
      expect(_unitsOfA(_layout('a', 4), 4), closeTo(600, 1e-9));
      expect(_unitsOfA(_layout('a', 200), 200), closeTo(400, 1e-9));
    });

    test('an explicit opsz wins', () {
      final layout = _layout('a', 8, variations: {'opsz': 72});
      expect(_unitsOfA(layout, 8), closeTo(400, 1e-9));
    });

    test('turned off, the face keeps its default', () {
      final layout = _layout('a', 8, opticalSizing: false);
      expect(_unitsOfA(layout, 8), closeTo(500, 1e-9));
      expect(layout.runs.single.face, same(_fonts.faces.single));
    });

    test('outlines follow the instance', () {
      final run = _layout('a', 8).runs.single;
      // The box's right edge sits 50 units inside the advance.
      expect(run.face.outline(run.glyphs.single).controlBounds.right, 550);
    });

    test('a fallback face takes the span size', () {
      final fonts = FontCollection()
        ..add(_static)
        ..add(_opsz);
      final layout = _layout('a', 8, fonts: fonts, family: 'Scene Layout');
      expect(layout.runs, hasLength(2));
      // The static font's "a" is 400 units, then U+E000 at opsz 8.
      expect(layout.lines.single.width, closeTo((400 + 660) * 8 / 1000, 1e-9));
    });
  });

  group('variations', () {
    test('set other axes', () {
      expect(
        _unitsOfA(_layout('a', 12, variations: {'wght': 900}), 12),
        closeTo(700, 1e-9),
      );
      // Optical sizing still applies, and the deltas add.
      expect(
        _unitsOfA(_layout('a', 8, variations: {'wght': 900}), 8),
        closeTo(800, 1e-9),
      );
    });

    test('a static face ignores them', () {
      final fonts = FontCollection()..add(_static);
      final layout = _layout(
        'a',
        8,
        variations: {'wght': 900},
        fonts: fonts,
        family: 'Scene Layout',
      );
      expect(layout.runs.single.face, same(fonts.faces.single));
      expect(layout.lines.single.width, closeTo(400 * 8 / 1000, 1e-9));
    });

    test('NaN is an argument error', () {
      expect(
        () => _layout('a', 12, variations: {'wght': double.nan}),
        throwsArgumentError,
      );
    });
  });

  group('instances', () {
    FontFace faceAt(double size, [Map<String, double> variations = const {}]) =>
        _layout('ab', size, variations: variations).runs.single.face;

    test('equal styles share one face', () {
      expect(faceAt(8), same(faceAt(8)));
      expect(faceAt(8, {'wght': 900}), same(faceAt(8, {'wght': 900})));
      expect(faceAt(8), isNot(same(faceAt(8, {'wght': 900}))));
    });

    test('the default instance is the face itself', () {
      expect(faceAt(12), same(_fonts.faces.single));
      expect(faceAt(12, {'wght': 400}), same(_fonts.faces.single));
    });

    test('sizes round to a quarter unit', () {
      expect(faceAt(9), same(faceAt(9.1)));
      expect(faceAt(9), isNot(same(faceAt(9.25))));
      // Sizes clamped to one end of the axis share it.
      expect(faceAt(4), same(faceAt(8)));
      expect(faceAt(100), same(faceAt(72)));
    });

    test('values clamped to one end share it', () {
      expect(faceAt(12, {'wght': 1000}), same(faceAt(12, {'wght': 900})));
    });
  });
}

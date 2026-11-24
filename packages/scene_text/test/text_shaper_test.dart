@TestOn('vm')
library;

import 'dart:io';

import 'package:scene_text/scene_text.dart';
import 'package:test/test.dart';

final FontFace _face = FontFace.parse(
  File('test/fonts/scene_text_test.ttf').readAsBytesSync(),
);

List<int> _advances(ShapedRun run) => [for (final a in run.advances) a.round()];

void main() {
  const shaper = OpenTypeShaper();

  // Expected values are the reference shaper's for the same font and text.
  test('matches the reference left to right', () {
    final run = shaper.shape('AVATo', 0, 5, _face);
    expect(run.glyphs, [2, 3, 2, 4, 5]);
    expect(run.clusters, [0, 1, 2, 3, 4]);
    expect(_advances(run), [520, 530, 600, 550, 600]);
    expect(
      [for (var g = 0; g < run.length; g++) run.unsafeToBreak(g)],
      [false, true, true, false, true],
    );
  });

  test('turns a feature off', () {
    final run = shaper.shape(
      'AVATo',
      0,
      5,
      _face,
      features: const [OpenTypeFeature('kern', 0)],
    );
    expect(_advances(run), [600, 600, 600, 600, 600]);
  });

  test('returns right-to-left runs in visual order', () {
    final run = shaper.shape('AVATo', 0, 5, _face, rightToLeft: true);
    expect(run.glyphs, [5, 4, 2, 3, 2]);
    expect(run.clusters, [4, 3, 2, 1, 0]);
    expect(_advances(run), [600, 550, 520, 530, 600]);
  });

  test('numbers clusters in UTF-16 units of the whole text', () {
    final run = shaper.shape('xA\u{1F600}Vx', 1, 5, _face);
    expect(run.glyphs, [2, 10, 3]);
    expect(run.clusters, [1, 2, 4]);
  });

  test('shapes an empty range', () {
    expect(shaper.shape('AV', 1, 1, _face).length, 0);
  });

  test('reused shaping storage resets context and preserves earlier runs', () {
    final first = shaper.shape('AVATo', 0, 5, _face);
    shaper.shape('xA\u{1F600}Vx', 1, 5, _face, rightToLeft: true);
    shaper.shape('AV', 1, 1, _face);
    final last = shaper.shape('AV', 0, 2, _face);
    expect(last.glyphs, [2, 3]);
    expect(last.clusters, [0, 1]);
    expect(_advances(last), [520, 600]);
    expect(first.glyphs, [2, 3, 2, 4, 5]);
    expect(first.clusters, [0, 1, 2, 3, 4]);
    expect(_advances(first), [520, 530, 600, 550, 600]);
  });

  test('plan reuse follows changes to the requested feature list', () {
    final features = [const OpenTypeFeature('kern', 0)];
    expect(_advances(shaper.shape('AV', 0, 2, _face, features: features)), [
      600,
      600,
    ]);
    features[0] = const OpenTypeFeature('kern');
    expect(_advances(shaper.shape('AV', 0, 2, _face, features: features)), [
      520,
      600,
    ]);
    features.clear();
    expect(_advances(shaper.shape('AV', 0, 2, _face, features: features)), [
      520,
      600,
    ]);
  });

  const arabic = '/System/Library/Fonts/SFArabic.ttf';
  test('joins Arabic and forms the lam-alef ligature', () {
    final face = FontFace.parse(File(arabic).readAsBytesSync());
    final run = shaper.shape(
      'سلام',
      0,
      4,
      face,
      rightToLeft: true,
      script: UnicodeScript.arabic,
    );
    expect(run.clusters, [3, 1, 0]);
  }, skip: File(arabic).existsSync() ? false : 'system font is absent');

  // Laid out only with AAT, so shaping uses the OpenType tables alone.
  const aatOnly = '/System/Library/Fonts/Supplemental/DevanagariMT.ttc';
  test('shapes a font laid out only with AAT', () {
    final face = FontFace.parse(File(aatOnly).readAsBytesSync());
    final run = shaper.shape('नमस्ते', 0, 6, face);
    expect(run.length, greaterThan(0));
    expect(run.glyphs, isNot(contains(0)));
  }, skip: File(aatOnly).existsSync() ? false : 'system font is absent');
}

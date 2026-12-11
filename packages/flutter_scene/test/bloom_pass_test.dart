@TestOn('vm')
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart' show BloomSettings;
import 'package:flutter_scene_core/src/flutter/geometry_conversions.dart';
import 'package:scene_world_3d/src/render/bloom_pass.dart';
import 'package:flutter_test/flutter_test.dart';

String _thresholdSource() =>
    File('shaders/flutter_scene_bloom_threshold.frag').readAsStringSync();

void main() {
  test('a shorter bloom chain keeps its brightness', () {
    for (final levels in [3, 4, 6]) {
      for (final scatter in [0.0, .7, 1.0]) {
        var up = 8000.0;
        for (var level = levels - 2; level >= 0; level--) {
          final weights = bloomUpsampleWeights(
            bloomLevelWeight(scatter),
            level,
            levels,
            normalization: 6,
          );
          up = weights.source * up + weights.base * 8000;
          if (level > 0) expect(up, closeTo(8000, 1e-6));
        }
        expect(up, closeTo(48000, 1e-6));
      }
    }
  });
  test('views sharing a reference size spread bloom alike', () {
    // A header, and a taller overlay the same character moves into.
    const header = ui.Size(820, 760);
    const overlay = ui.Size(820, 2568);
    double texel(ui.Size view, {double? reference}) =>
        view.height /
        bloomBaseSize(view.toSize2D(), reference: reference).height;
    expect(texel(overlay), greaterThan(texel(header) * 3));
    expect(
      texel(overlay, reference: 820),
      closeTo(texel(header, reference: 820), 1e-9),
    );
    // The view measured against its own size is unchanged.
    expect(
      bloomBaseSize(header.toSize2D(), reference: 820),
      bloomBaseSize(header.toSize2D()),
    );
  });

  test('the default scatter weights every mip equally', () {
    expect(bloomLevelWeight(0.7), 1.0);
    expect(_mipWeights(1.0, 6), everyElement(closeTo(1.0, 1e-9)));
  });

  test('scatter widens monotonically at constant brightness', () {
    var previous = 0.0;
    for (var scatter = 0.0; scatter <= 1.0; scatter += 0.1) {
      final weight = bloomLevelWeight(scatter);
      expect(weight, greaterThan(previous));
      previous = weight;
      final mips = _mipWeights(weight, 6);
      expect(mips.reduce((a, b) => a + b), closeTo(6, 1e-9));
      for (var level = 1; level < 6; level++) {
        expect(mips[level] / mips[level - 1], closeTo(weight, 1e-9));
      }
    }
  });

  test('intermediate mips stay within their inputs at full scatter', () {
    // Constant 8000 mips sum to 48000, inside half-float range, and no
    // intermediate may pass 8000 on the way there.
    const levels = 6;
    final weight = bloomLevelWeight(1.0);
    var up = 8000.0;
    for (var level = levels - 2; level >= 0; level--) {
      final w = bloomUpsampleWeights(weight, level, levels);
      up = w.source * up + w.base * 8000.0;
      if (level > 0) expect(up, closeTo(8000.0, 1e-6));
    }
    expect(up, closeTo(48000.0, 1e-6));
  });

  test('a prefilter wider than the tap budget adds an exact box stage', () {
    expect(bloomPrefilterScale(9.14), 1);
    expect(bloomPrefilterScale(15), 1);
    // 5120 and 6144 pixel targets over a 256 pixel first mip.
    expect(bloomPrefilterScale(20), 2);
    expect(bloomPrefilterScale(24), 2);
    for (final footprint in [16.0, 20.0, 24.0, 40.0, 100.0, 225.0]) {
      final scale = bloomPrefilterScale(footprint);
      // Each stage's box spans at most one texel past its footprint.
      expect(footprint / scale + 1, lessThanOrEqualTo(kMaxBloomThresholdTaps));
      expect(scale + 1, lessThanOrEqualTo(kMaxBloomThresholdTaps));
    }
  });

  test(
    'firefly suppression is on by default and only weights the threshold',
    () {
      expect(BloomSettings().fireflySuppression, isTrue);
      final source = _thresholdSource();
      // Firefly suppression can be turned off independently. The knee still
      // needs individual samples (e.g. one hot texel in a dark 2x2 block).
      final main = source.substring(source.indexOf('void main()'));
      final box = main.indexOf('if (threshold_info.apply_threshold < 0.5)');
      final reduction = main.indexOf('ReduceBox(');
      final threshold = main.indexOf('ThresholdBox(');
      expect(box, isNonNegative);
      expect(reduction, greaterThan(box));
      expect(threshold, greaterThan(reduction));
      expect(main, isNot(contains('firefly_scale')));
      // Weights stay local to aligned 2x2 groups, so a uniformly bright region
      // keeps its full brightness.
      expect(source, contains('const int kMaxGroups = kMaxTaps / 2 + 1;'));
    },
  );

  test('highlights compress softly toward 1000 before they bloom', () {
    expect(BloomSettings().highlight, 1000.0);
    final source = _thresholdSource();
    // Compression runs before the threshold, within each texel's tap.
    final early = source.indexOf('vec3 Threshold(');
    final compress = source.indexOf(
      '1.0 / (1.0 + brightness / threshold_info.highlight)',
    );
    final soft = source.indexOf('// Soft knee around the threshold');
    expect(early, isNonNegative);
    expect(compress, greaterThan(early));
    expect(soft, greaterThan(compress));
  });

  test('the threshold shader loop bound matches the Dart cap', () {
    final source = _thresholdSource();
    expect(source, contains('const int kMaxTaps = $kMaxBloomThresholdTaps;'));
  });
}

// Each downsample mip's weight in the finished bloom.
List<double> _mipWeights(double levelWeight, int levels) {
  // Contribution of every mip to the current upsample level.
  var contribution = List<double>.filled(levels, 0)..[levels - 1] = 1.0;
  for (var level = levels - 2; level >= 0; level--) {
    final w = bloomUpsampleWeights(levelWeight, level, levels);
    contribution = [
      for (var j = 0; j < levels; j++)
        contribution[j] * w.source + (j == level ? w.base : 0.0),
    ];
  }
  return contribution;
}

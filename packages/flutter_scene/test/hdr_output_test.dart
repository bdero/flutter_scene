// The settings of extended range output and what the resolve packs for it.
// Showing a frame brighter than white needs a WebGPU page and a display with
// the range.

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/resolve_info.dart';

void main() {
  test('extended range is off by default', () {
    final settings = HdrOutputSettings();
    expect(settings.enabled, isFalse);
    expect(settings.headroom, 4.0);
    expect(settings.requireExtendedRangeDisplay, isTrue);
    expect(settings.activeHeadroom, 1.0);
  });

  test('a headroom of 1 or less is standard range', () {
    final settings = HdrOutputSettings()
      ..enabled = true
      ..headroom = 1.0;
    expect(settings.activeHeadroom, 1.0);
  });

  test(
    'a backend without an extended range canvas stays in standard range',
    () {
      // flutter test runs the native backend, whose surface has none.
      expect(HdrOutputSettings.isSupported, isFalse);
      expect(HdrOutputSettings.isAvailable, isFalse);
      final settings = HdrOutputSettings()
        ..enabled = true
        ..requireExtendedRangeDisplay = false;
      expect(settings.activeHeadroom, 1.0);
    },
    testOn: 'vm',
  );

  group('the resolve', () {
    Float32List pack({double headroom = 1.0, bool dither = false}) =>
        packResolveInfo(
          exposure: 1,
          toneMappingMode: ToneMappingMode.pbrNeutral,
          flipY: false,
          time: 0,
          settings: PostProcessSettings()..dither = dither,
          hdrHeadroom: headroom,
        );

    test('packs a headroom of 1 in standard range', () {
      expect(pack()[9], 1.0);
      expect(pack(headroom: 0.25)[9], 1.0);
    });

    test('packs the headroom an extended range target takes', () {
      expect(pack(headroom: 4)[9], 4.0);
    });

    test('dithers a standard range target only', () {
      expect(pack(dither: true)[34], 1.0);
      expect(pack(dither: true, headroom: 4)[34], 0.0);
    });
  });
}

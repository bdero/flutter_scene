import 'dart:math' as math;

import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_test/flutter_test.dart';

class _Clip extends AudioClip {
  @override
  Duration? get duration => null;

  @override
  bool get isDisposed => false;

  @override
  void dispose() {}
}

void main() {
  test('plays every take before any comes back, and none twice running', () {
    for (final count in [2, 3, 7]) {
      final clips = [for (var i = 0; i < count; i++) _Clip()];
      final takes = AudioTakes(clips, random: math.Random(count));
      AudioClip? last;
      for (var round = 0; round < 200; round++) {
        final heard = <AudioClip>{};
        for (var i = 0; i < count; i++) {
          final take = takes.next();
          expect(take, isNot(same(last)));
          heard.add(last = take);
        }
        expect(heard, hasLength(count));
      }
    }
  });

  test('the order changes from round to round', () {
    final takes = AudioTakes([
      for (var i = 0; i < 6; i++) _Clip(),
    ], random: math.Random(1));
    String round() =>
        [for (var i = 0; i < 6; i++) takes.clips.indexOf(takes.next())].join();
    expect({for (var i = 0; i < 20; i++) round()}.length, greaterThan(10));
  });

  test('a single take repeats, and none is refused', () {
    final only = _Clip();
    final takes = AudioTakes([only]);
    expect([takes.next(), takes.next()], [only, only]);
    expect(() => AudioTakes(const []), throwsArgumentError);
  });
}

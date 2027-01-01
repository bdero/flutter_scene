@TestOn('vm')
library;

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

// The template is copied into apps, so no package holds it.
// ignore: avoid_relative_lib_imports
import '../../templates/arena/lib/lettering.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/arena/lib/runes.dart';

void main() {
  test('the futhorc is twenty eight letters, no two alike', () {
    expect(futhorc, hasLength(28));
    expect({for (final rune in futhorc) rune.name}, hasLength(28));
    expect({for (final rune in futhorc) '${rune.strokes}'}, hasLength(28));
    for (final rune in futhorc) {
      final points = rune.strokes.expand((stroke) => stroke);
      expect(points.map((p) => p.$1).reduce(math.min), 0, reason: rune.name);
      expect(points.map((p) => p.$2).reduce(math.min), 0, reason: rune.name);
      expect(points.map((p) => p.$2).reduce(math.max), 1, reason: rune.name);
    }
  });

  test('the ring has a stone to a letter, with no gap and no overlap', () {
    expect(RuneRing.count, futhorc.length);
    expect(RuneRing.sector * RuneRing.count, closeTo(math.pi * 2, 1e-9));
    for (var i = 0; i < RuneRing.count; i++) {
      final end = RuneRing.start(i) + RuneRing.sector;
      expect(end, closeTo(RuneRing.start(i + 1), 1e-9));
    }
  });

  test('every letter lies on the flat of its own stone', () {
    const lost = RuneRing.joint + RuneRing.wear;
    // Half the width it is cut with.
    const half = 0.035;
    for (final (i, rune) in futhorc.indexed) {
      var (low, high) = (double.infinity, double.negativeInfinity);
      for (final (x, y) in rune.strokes.expand((stroke) => stroke)) {
        final (px, py) = RuneRing.place(i, x, y);
        final radius = math.sqrt(px * px + py * py);
        final turn = math.atan2(py, px) - RuneRing.center(i);
        final aside = math.atan2(math.sin(turn), math.cos(turn));
        final edge = RuneRing.sector / 2 - (lost + half) / radius;
        expect(aside.abs(), lessThan(edge), reason: rune.name);
        expect(radius, greaterThan(RuneRing.lower + half), reason: rune.name);
        expect(radius, lessThan(RuneRing.upper - half), reason: rune.name);
        low = math.min(low, aside * radius);
        high = math.max(high, aside * radius);
      }
      expect(low + high, closeTo(0, 0.02), reason: '${rune.name} is centered');
    }
    expect(RuneRing.lower, greaterThan(RuneRing.inner + lost));
    expect(RuneRing.upper, lessThan(RuneRing.outer - lost));
  });

  test('growing wakes every letter once before any comes again', () {
    final woken = [for (var i = 1; i <= 28; i++) runeOf(i)];
    expect(woken.toSet(), hasLength(28));
    expect(runeOf(29), runeOf(1));
    // A player is told what the early ones mean.
    expect(
      woken.take(20).map((i) => futhorc[i].gloss),
      everyElement(isNotNull),
    );
  });

  test('the display hand can set every letter and digit', () {
    for (final letter in 'abcdefghijklmnopqrstuvwxyzæþð0123456789’'.split('')) {
      final glyph = Hand.glyph(letter);
      expect(glyph, isNotNull, reason: letter);
      expect(glyph!.part(1).isEmpty, isFalse, reason: letter);
      expect(glyph.part(0.3).isEmpty, isFalse, reason: letter);
    }
    final (letters, width) = Hand.set('Dægred watch');
    expect(letters, hasLength(11));
    expect(width, greaterThan(letters.last.$2));
  });
}

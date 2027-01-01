@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_text/scene_text.dart';

// ignore: avoid_relative_lib_imports
import '../../templates/stacker/lib/title.dart';

void main() {
  late final TitleStones title;

  setUpAll(() {
    // A workspace run can start in a sibling package.
    final font = ['', '../flutter_scene/']
        .map((at) => File('${at}templates/stacker/assets/fonts/Fraunces.ttf'))
        .firstWhere((file) => file.existsSync());
    final fonts = FontCollection()..add(font.readAsBytesSync());
    title = TitleStones(
      (text) => TextLayout(fonts, [
        StyledText(
          text,
          const TextRunStyle(
            size: 100,
            variations: {'opsz': 144, 'wght': 900, 'SOFT': 100, 'WONK': 0},
          ),
        ),
      ]),
    );
  });

  test('the name is five letters and a dot, each a stone of its own', () {
    expect(title.stones, hasLength(6));
    for (final tolerance in [0.1, 0.9]) {
      expect(title.extrude(tolerance: tolerance), hasLength(6));
    }
    final [_, _, i, _, _, dot] = title.stones;
    // The dot rests on the dotless letter, so neither may bring its own.
    final stem = title.extrude(tolerance: 0.1)[2];
    expect(stem.bounds.max.y, lessThan(0.5));
    expect(dot.place.x, i.place.x);
    expect(dot.place.y, closeTo(stem.bounds.max.y, 0.02));
  });

  test('every letter lands hard once, and goes under once', () {
    final landed = <int>[], sunk = <int>[];
    title
      ..onLand = (stone) {
        if (stone.height.velocity < -2) landed.add(stone.order);
      }
      ..onSink = (stone) => sunk.add(stone.order);
    void run(double seconds) {
      for (var t = 0.0; t < seconds; t += 1 / 60) {
        title.update(1 / 60);
      }
    }

    for (var i = 0; i < 2; i++) {
      title.drop(delay: 0.3);
      run(4);
      expect(landed, [0, 1, 2, 3, 4, 5]);
      expect(sunk, isEmpty);
      title.knock();
      run(4);
      expect(landed, hasLength(6));
      expect(sunk, unorderedEquals([0, 1, 2, 3, 4, 5]));
      landed.clear();
      sunk.clear();
    }
  });

  test('each letter stands against the next', () {
    final stones = title.stones.take(5).toList();
    for (var i = 1; i < stones.length; i++) {
      final gap =
          stones[i].place.x -
          stones[i].width / 2 -
          stones[i - 1].place.x -
          stones[i - 1].width / 2;
      expect(gap, inInclusiveRange(-0.03, 0.05));
    }
  });
}

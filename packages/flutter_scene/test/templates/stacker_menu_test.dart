@TestOn('vm')
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: avoid_relative_lib_imports
import '../../templates/stacker/lib/interface.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/stacker/lib/menu.dart';

// The stones turned as the scene turns them, worked out apart from the stack's
// own sums. The peg comes after the body when it is out.
List<Obb3> _boxesOf(MenuStone stone) {
  final turn = Matrix3.rotationY(stone.yaw)
    ..multiply(Matrix3.rotationX(stone.roll));
  final give = stone.squash;
  Obb3 box(Vector3 middle, Vector3 half) => Obb3.centerExtentsAxes(
    stone.middle + turn.transformed(middle..multiply(Vector3(1, give, give))),
    half..multiply(Vector3(1, give, give)),
    turn.getColumn(0),
    turn.getColumn(1),
    turn.getColumn(2),
  );

  final peg = max(0.0, stone.pegOut.value);
  return [
    box(
      Vector3.zero(),
      Vector3(stone.width.value, MenuStone.thick, MenuStone.thick) / 2,
    ),
    if (peg > 0.02)
      box(
        stone.pegPlace,
        Vector3(MenuStone.pegWidth, MenuStone.pegSize, MenuStone.pegSize) *
            (peg / 2),
      ),
  ];
}

// How far [a] is into [b], or how far apart they are when negative.
double _overlap(Obb3 a, Obb3 b) {
  final apart = b.center - a.center;
  final own = [a.axis0, a.axis1, a.axis2], other = [b.axis0, b.axis1, b.axis2];
  double reach(Obb3 box, List<Vector3> axes, Vector3 along) => [
    for (var i = 0; i < 3; i++) (axes[i].dot(along) * box.halfExtents[i]).abs(),
  ].reduce((x, y) => x + y);

  var least = double.infinity;
  for (final along in [
    ...own,
    ...other,
    for (final x in own)
      for (final y in other) x.cross(y),
  ]) {
    if (along.length2 < 1e-9) continue;
    final axis = along.normalized();
    final depth =
        reach(a, own, axis) + reach(b, other, axis) - apart.dot(axis).abs();
    least = min(least, depth);
  }
  return least;
}

MenuItem _word(String word) => MenuItem(word);

final _pause = [
  for (final word in ['Carry on', 'Start again', 'Settings', 'Walk away'])
    _word(word),
];
final _ending = [_word('Build again'), _word('Walk away')];

List<MenuItem> _settings({
  int detail = 0,
  int pace = 0,
  bool sound = true,
  bool touch = true,
}) {
  const names = ['Auto', 'Low', 'Medium', 'High'];
  return [
    MenuItem(names[detail % 4], note: 'Detail', next: _word('next')),
    MenuItem(
      '',
      note: 'Pace',
      picture: Picture.groove,
      notches: const ['Auto', '60', '30'],
      notch: pace,
    ),
    MenuItem(sound ? 'Heard' : 'Hushed', note: 'Sound', next: _word('other')),
    MenuItem(touch ? 'Felt' : 'Still', note: 'Touch', next: _word('other')),
    _word('Done'),
  ];
}

class _Watch {
  final MenuStack stack = MenuStack();
  double worst = double.negativeInfinity;
  int frames = 0;
  List<Vector3>? _last;
  double fastest = 0;

  void show(
    List<MenuItem> items, {
    Arrival arrival = Arrival.shoved,
    bool fromBothSides = false,
    int direction = 1,
  }) => stack.show(
    items,
    arrival: arrival,
    fromBothSides: fromBothSides,
    direction: direction,
    lengthOf: (stone, item) =>
        item.note != null ? 3.4 : 2.5 + item.word.length * 0.08,
  );

  void run(double seconds, {double dt = 1 / 60}) {
    for (var t = 0.0; t < seconds; t += dt) {
      stack.update(dt);
      frames++;
      final shown = [for (final stone in stack.stones) stone.isShown];
      final boxes = [
        for (final stone in stack.stones)
          stone.isShown ? _boxesOf(stone) : const <Obb3>[],
      ];
      for (var i = 0; i < boxes.length; i++) {
        for (var j = i + 1; j < boxes.length; j++) {
          for (final a in boxes[i]) {
            for (final b in boxes[j]) {
              worst = max(worst, _overlap(a, b));
            }
          }
        }
      }
      final now = [for (final stone in stack.stones) stone.middle.clone()];
      if (_last case final last?) {
        for (var i = 0; i < now.length; i++) {
          if (!shown[i] || !_wasShown[i]) continue;
          // Well under the water, out of view.
          if (max(now[i].y, last[i].y) < -2) continue;
          fastest = max(fastest, now[i].distanceTo(last[i]) / dt);
        }
      }
      _last = now;
      _wasShown = shown;
    }
  }

  List<bool> _wasShown = List.filled(5, false);
}

void main() {
  for (final isCalm in [false, true]) {
    for (final fromBothSides in [false, true]) {
      test('no stone enters another, calm $isCalm, both sides '
          '$fromBothSides', () {
        final watch = _Watch()..stack.isCalm = isCalm;
        void check(String what) {
          expect(watch.worst, lessThan(1e-6), reason: what);
          // Far quicker than any stone needs to go, so a jump would show.
          expect(watch.fastest, lessThan(70), reason: '$what jumps');
        }

        watch
          ..show(_pause, fromBothSides: fromBothSides)
          ..run(1.5);
        check('opening');
        for (var i = 0; i < 4; i++) {
          watch
            ..stack.focus = i
            ..run(0.3)
            ..stack.stones[i].press.impulse(-5)
            ..run(0.3);
        }
        check('focus and press');
        watch
          ..show(_settings())
          ..run(1.2);
        check('rolling to the settings');
        for (final pace in [1, 2, 0]) {
          watch
            ..show(_settings(pace: pace))
            ..run(0.2);
        }
        for (final (detail, direction) in [(1, 1), (2, 1), (1, -1), (0, -1)]) {
          watch
            ..show(_settings(detail: detail), direction: direction)
            ..run(0.25);
        }
        watch
          ..show(_settings(touch: false))
          ..run(0.8)
          ..show(_settings(sound: false, touch: false))
          ..run(0.8);
        check('changing the settings');
        watch
          ..show(_pause, direction: -1)
          ..run(1)
          ..stack.hide()
          ..run(1.5);
        check('closing');
        expect(watch.stack.isHidden, isTrue);

        watch
          ..show(_ending, arrival: Arrival.raised)
          ..run(1.5);
        check('rising at the end of a run');
        watch
          ..show(_settings(), arrival: Arrival.raised)
          ..run(1.5)
          ..show(_ending, arrival: Arrival.raised, direction: -1)
          ..run(1.5)
          ..stack.hide()
          ..run(1.5);
        check('settings under the ending');
        expect(watch.stack.isHidden, isTrue);
      });
    }
  }

  test('no stone enters another however the menu is hurried', () {
    for (var seed = 0; seed < 120; seed++) {
      final random = Random(seed), watch = _Watch();
      final menus = [_pause, _ending, _settings(), _settings(detail: 2)];
      for (var i = 0; i < 40; i++) {
        switch (random.nextInt(6)) {
          case 0 || 1:
            watch.show(
              menus[random.nextInt(menus.length)],
              arrival: Arrival.values[random.nextInt(2)],
              fromBothSides: random.nextBool(),
              direction: random.nextBool() ? 1 : -1,
            );
          case 2:
            watch.stack.hide();
          case 3:
            watch.stack.stones[random.nextInt(5)].press.impulse(-5);
          default:
            watch.stack.focus = random.nextInt(5);
        }
        watch.run(
          random.nextDouble() * 0.5,
          dt: [1 / 120, 1 / 60, 1 / 15][seed % 3],
        );
        expect(watch.worst, lessThan(1e-6), reason: 'seed $seed, step $i');
        expect(
          watch.fastest,
          lessThan(70),
          reason: 'seed $seed, step $i jumps',
        );
      }
    }
  });

  test('each stone is heard to set off once and to rest once', () {
    for (final arrival in Arrival.values) {
      final watch = _Watch(), heard = <MenuMove>[];
      watch.stack.onMove = heard.add;
      void expectHeard(Map<MenuMove, int> counts, String what) {
        expect(
          {
            for (final move in heard)
              move: heard.where((m) => m == move).length,
          },
          counts,
          reason: '$arrival, $what',
        );
        heard.clear();
      }

      watch
        ..show(_pause, arrival: arrival)
        ..run(3);
      expectHeard({MenuMove.arrive: 4, MenuMove.rest: 4}, 'opening');
      watch
        ..show(_settings(), arrival: arrival)
        ..run(3);
      expectHeard({
        MenuMove.roll: 4,
        MenuMove.arrive: 1,
        MenuMove.rest: 5,
      }, 'to the settings');
      watch
        ..show(_settings(sound: false), arrival: arrival)
        ..run(3);
      expectHeard({MenuMove.roll: 1, MenuMove.rest: 1}, 'a choice');
      watch
        ..show(_settings(sound: false, pace: 1), arrival: arrival)
        ..run(3);
      expectHeard({MenuMove.slide: 1}, 'the peg');
      // The same stones shown again say nothing.
      watch
        ..show(_settings(sound: false, pace: 1), arrival: arrival)
        ..stack.focus = 2
        ..run(3);
      expectHeard({}, 'nothing new');
      watch
        ..stack.hide()
        ..run(3);
      expectHeard({MenuMove.leave: 5}, 'closing');
    }
  });

  test('a settled stack is stones set on stones', () {
    final watch = _Watch()
      ..show(_settings())
      ..run(3);
    final stones = watch.stack.stones;
    for (var i = 0; i < 4; i++) {
      final gap =
          stones[i].middle.y -
          stones[i].reach.below -
          stones[i + 1].middle.y -
          stones[i + 1].reach.above;
      expect(gap, closeTo(MenuStack.joint, 1e-3));
    }
    // The one with the focus slides out along its length and no other way.
    final before = stones[2].middle.clone();
    watch
      ..stack.focus = 2
      ..run(2);
    expect(stones[2].middle.x, greaterThan(before.x + 0.05));
    expect(stones[2].middle.y, closeTo(before.y, 1e-3));
    expect(stones[2].middle.z, before.z);
  });
}

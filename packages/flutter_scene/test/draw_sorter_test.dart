import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/render/draw_sorter.dart';

typedef _Draw = ({double order, int state, double depth});

void main() {
  test('orders like a comparison sort over the same keys, ties in order', () {
    final sorter = DrawSorter();
    for (var seed = 0; seed < 300; seed++) {
      final random = Random(seed);
      final count = random.nextInt(seed.isEven ? 40 : 3000);
      const orders = [-1e9, -2.5, -0.1, 0.0, 0.1, 0.1000000001, 3.0, 1e300];
      final states = [
        for (var i = 0; i < 1 + seed % 50; i++) random.nextInt(0xffffffff),
      ];
      final draws = <_Draw>[
        for (var i = 0; i < count; i++)
          (
            order: seed % 3 == 0 ? orders[random.nextInt(orders.length)] : 0,
            state: states[random.nextInt(states.length)],
            // A quarter unit apart, so many draws tie.
            depth: (random.nextInt(800) - 100) / 4,
          ),
      ];

      sorter.begin(count);
      for (var i = 0; i < count; i++) {
        sorter.floats[i] = draws[i].depth;
      }
      sorter.sortByFloats();
      for (var i = 0; i < count; i++) {
        sorter.ints[i] = draws[i].state;
      }
      sorter.sortByInts();
      for (var i = 0; i < count; i++) {
        sorter.doubles[i] = draws[i].order;
      }
      sorter.sortByDoubles();

      final expected = List.generate(count, (i) => i)
        ..sort((a, b) {
          final byOrder = draws[a].order.compareTo(draws[b].order);
          if (byOrder != 0) return byOrder;
          final byState = draws[a].state.compareTo(draws[b].state);
          if (byState != 0) return byState;
          final byDepth = draws[a].depth.compareTo(draws[b].depth);
          return byDepth != 0 ? byDepth : a - b;
        });
      expect(sorter.order.sublist(0, count), expected, reason: 'seed $seed');
    }
  });

  test('infinite keys sort to the ends', () {
    final sorter = DrawSorter()..begin(4);
    sorter.floats.setAll(0, [1, double.infinity, double.negativeInfinity, -1]);
    sorter.sortByFloats();
    expect(sorter.order.take(4), [2, 3, 0, 1]);
  });
}

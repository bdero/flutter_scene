"""Check the launch order without building either app."""
import itertools
import unittest

import compare_draws as bench


class DrawComparisonTest(unittest.TestCase):
    def test_positions_and_predecessors(self):
        for paths in (bench.PATHS, bench.PATHS + bench.BATCHES):
            orders = bench.launch_orders(paths)
            for row in orders:
                self.assertCountEqual(row, paths)
            for position in zip(*orders):
                self.assertCountEqual(position, paths * 2)
            pairs = [pair for row in orders for pair in zip(row, row[1:])]
            self.assertCountEqual(pairs, list(itertools.permutations(paths, 2)) * 2)


if __name__ == '__main__':
    unittest.main()

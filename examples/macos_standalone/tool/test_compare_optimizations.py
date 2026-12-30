"""Checks for the optimization comparison that need no GPU or app binaries."""
import itertools
from pathlib import Path
import tempfile
import unittest

import compare_optimizations as bench


class OptimizationComparisonTest(unittest.TestCase):
    def test_pairs_by_round_before_taking_median(self):
        delta, wins = bench.paired_change({1: 20, 2: 100, 3: 50},
                                         {2: 80, 3: 60, 1: 40})
        self.assertAlmostEqual(delta, 20)
        self.assertEqual(wins, 2)
        with self.assertRaises(ValueError):
            bench.paired_change({1: 10}, {2: 10})

    def test_positions_and_predecessors(self):
        rounds = [bench.schedule(i) for i in range(len(bench.MODES))]
        for sequence in [*rounds, *zip(*rounds)]:
            self.assertCountEqual(sequence, bench.MODES)
        pairs = [pair for row in rounds for pair in zip(row, row[1:])]
        self.assertCountEqual(pairs, itertools.permutations(bench.MODES, 2))

    def test_bounded_edge_noise(self):
        rows = [dict(scenario='orrery', width=100, height=100)]
        with tempfile.TemporaryDirectory() as path:
            folder = Path(path)
            file = folder / 'orrery.rgba'
            reference = {}
            rgba = bytearray(40000)
            rgba[0] = 128
            file.write_bytes(rgba)
            bench.check_images(folder, rows, reference)
            rgba[0] += 1
            file.write_bytes(rgba)
            check = bench.check_images(folder, rows, reference)['orrery']
            self.assertEqual(check, dict(changedPixels=1, absoluteError=1, peakError=1))
            rgba[0] += 50
            file.write_bytes(rgba)
            with self.assertRaises(ValueError):
                bench.check_images(folder, rows, reference)

    def test_capture_validation(self):
        rows = [dict(scenario='test', width=2, height=1)]
        with tempfile.TemporaryDirectory() as path:
            folder = Path(path)
            file = folder / 'test.rgba'
            reference = {}
            file.write_bytes(bytes(range(8)))
            bench.check_images(folder, rows, reference)
            bench.check_images(folder, rows, reference)
            for incorrect in (bytes(8), bytes(4), bytes(reversed(range(8)))):
                file.write_bytes(incorrect)
                with self.assertRaises(ValueError):
                    bench.check_images(folder, rows, reference)


if __name__ == '__main__':
    unittest.main()

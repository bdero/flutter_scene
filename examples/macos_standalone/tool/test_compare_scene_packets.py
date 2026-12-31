"""Checks that the Scene comparison detects missing or merged draws."""
import unittest

from compare_scene_packets import validate_coverage


def row(direct, indexed, packets=0, batch=0):
    metrics = dict(directDraws=direct, indexedDraws=indexed,
                   packetDraws=packets, batchDraws=batch)
    return dict(scenario='test', samples=180, draws=(direct + indexed) * 180,
                metrics={key: dict(p50=value) for key, value in metrics.items()})


class ScenePacketTest(unittest.TestCase):
    def test_counts_both_types_in_stream(self):
        validate_coverage([row(1, 48, packets=49)], 'packets', False)
        with self.assertRaises(ValueError):
            validate_coverage([row(1, 48, packets=1)], 'packets', False)

    def test_requires_both_tile_passes_and_fullscreen_draw(self):
        for mode in ('fixed', 'bulk', 'replay'):
            validate_coverage([row(32769, 0, batch=32768)], mode, True)
            with self.assertRaises(ValueError):
                validate_coverage([row(32769, 0, batch=16384)], mode, True)
            with self.assertRaises(ValueError):
                validate_coverage([row(32768, 0, batch=32768)], mode, True)

    def test_merged_control_is_separate(self):
        validate_coverage([row(3, 0)], 'merged', True)
        with self.assertRaises(ValueError):
            validate_coverage([row(3, 0)], 'metal', True)


if __name__ == '__main__':
    unittest.main()

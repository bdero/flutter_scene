"""Run with Blender's Python: blender -b --python-exit-code 1 --python test_usd_groom.py."""
import sys
import unittest
from pathlib import Path

import numpy as np
from pxr import Gf, Usd, UsdGeom

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / 'packages/scene_groom/tool'))
from convert_usd_groom import read_curves, read_metadata


class BasisCurvesTest(unittest.TestCase):
    def setUp(self):
        self.stage = Usd.Stage.Open(str(Path(__file__).with_name('tapered-groom.usda')))
        self.tapered = UsdGeom.BasisCurves.Get(self.stage, '/Study/Tapered')
        self.time = Usd.TimeCode.Default()

    def test_taper_survives_sampling_and_unit_conversion(self):
        offsets, points, radii = read_curves(self.stage, self.tapered, self.time, 2)
        np.testing.assert_array_equal(offsets, [0, 5])
        np.testing.assert_allclose(points[[0, 2, 4]], [
            [.02, 0, 0], [.02, .06, 0], [.02, .12, -.02],
        ])
        np.testing.assert_allclose(radii, [.006, .004, .002, .001, 0])
        self.assertEqual(read_metadata(self.tapered, self.time, 1), {
            'version': 1, 'strandIds': [42], 'groupIds': [2],
        })

    def test_oriented_ribbon_requires_its_normals(self):
        ribbon = UsdGeom.BasisCurves.Get(self.stage, '/Study/OrientedRibbon')
        with self.assertRaisesRegex(ValueError, 'Oriented USD ribbons'):
            read_curves(self.stage, ribbon, self.time, 2)

    def test_uniform_axis_lengths_do_not_make_shear_safe(self):
        transform = Gf.Matrix4d(1)
        transform.SetRow(1, Gf.Vec4d(.6, .8, 0, 0))
        xform = UsdGeom.Xformable(self.tapered.GetPrim())
        xform.AddTransformOp().Set(transform)
        with self.assertRaisesRegex(ValueError, 'shear'):
            read_curves(self.stage, self.tapered, self.time, 2)


if __name__ == '__main__':
    unittest.main(argv=[__file__])

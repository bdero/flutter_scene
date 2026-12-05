"""Convert one USD BasisCurves prim to a Flutter Scene packed strand cache."""
import argparse
import json
import sys
from pathlib import Path

import numpy as np
from pxr import Gf, Usd, UsdGeom

sys.path.insert(0, str(Path(__file__).parent))
from convert_alembic import pack_engine_space


def cubic_weights(basis, t):
    t2, t3 = t * t, t * t * t
    if basis == 'bezier':
        s = 1 - t
        return s**3, 3 * s * s * t, 3 * s * t2, t3
    if basis == 'bspline':
        return (
            (1 - 3 * t + 3 * t2 - t3) / 6,
            (4 - 6 * t2 + 3 * t3) / 6,
            (1 + 3 * t + 3 * t2 - 3 * t3) / 6,
            t3 / 6,
        )
    if basis == 'catmullRom':
        return (
            (-t + 2 * t2 - t3) / 2,
            (2 - 5 * t2 + 3 * t3) / 2,
            (t + 4 * t2 - 3 * t3) / 2,
            (-t2 + t3) / 2,
        )
    raise ValueError(f'Unsupported USD curve basis: {basis}')


def read_metadata(schema, time, count):
    result = {'version': 1, 'strandIds': list(range(count))}
    primvars = UsdGeom.PrimvarsAPI(schema.GetPrim())
    for key, name in (
        ('strandIds', 'groom_id'), ('groupIds', 'groom_group_id'),
        ('guideIds', 'groom_guide_id'), ('rootUvs', 'groom_root_uv'),
    ):
        var = primvars.GetPrimvar(name)
        if not var or var.GetInterpolation() != 'uniform':
            continue
        values = var.ComputeFlattened(time)
        if len(values) != count:
            raise ValueError(f'{name} does not match the number of curves')
        if key == 'rootUvs':
            result[key] = [float(component) for root in values for component in root]
        else:
            result[key] = [int(value) for value in values]
    return result


def read_curves(stage, schema, time, subdivisions):
    count = list(schema.GetCurveVertexCountsAttr().Get(time) or [])
    positions = np.asarray(schema.GetPointsAttr().Get(time) or [], dtype=np.float64)
    if (
        not count or min(count) < 2 or positions.shape != (sum(count), 3)
        or not np.isfinite(positions).all()
    ):
        raise ValueError('Missing or inconsistent BasisCurves topology.')
    if schema.GetWrapAttr().Get(time) != 'nonperiodic':
        raise ValueError('This converter expects nonperiodic BasisCurves.')
    curve_type = schema.GetTypeAttr().Get(time)
    if curve_type not in ('linear', 'cubic'):
        raise ValueError(f'Unsupported USD curve type: {curve_type}')
    basis = schema.GetBasisAttr().Get(time)
    segments = list(schema.ComputeSegmentCounts(time))
    if len(segments) != len(count) or min(segments) <= 0:
        raise ValueError('Invalid BasisCurves segment counts.')

    primvars = UsdGeom.PrimvarsAPI(schema.GetPrim())
    normal_primvar = primvars.GetPrimvar('normals')
    if schema.GetNormalsAttr().Get(time) or (
        normal_primvar and normal_primvar.ComputeFlattened(time)
    ):
        raise ValueError('Oriented USD ribbons require a normal stream; convert these to mesh cards.')

    width_primvar = primvars.GetPrimvar('widths')
    if width_primvar and width_primvar.GetAttr().HasAuthoredValueOpinion():
        width = width_primvar.ComputeFlattened(time)
        interpolation = width_primvar.GetInterpolation()
    else:
        width = schema.GetWidthsAttr().Get(time)
        interpolation = schema.GetWidthsInterpolation()
    if not width:
        raise ValueError('Author widths for this groom before converting.')
    width = np.asarray(width, dtype=np.float64)
    sizes = {
        'constant': 1, 'uniform': len(count), 'vertex': sum(count),
        'varying': sum(n + 1 for n in segments),
    }
    if interpolation not in sizes or len(width) != sizes[interpolation]:
        raise ValueError(f'Width counts do not match {interpolation} interpolation.')
    if not np.isfinite(width).all() or np.any(width < 0):
        raise ValueError('Widths must be finite and nonnegative.')

    transform = UsdGeom.XformCache(time).GetLocalToWorldTransform(schema.GetPrim())
    axes = np.asarray([tuple(transform.TransformDir(v)) for v in (
        Gf.Vec3d(1, 0, 0), Gf.Vec3d(0, 1, 0), Gf.Vec3d(0, 0, 1),
    )])
    scale = np.linalg.norm(axes[0])
    if not np.isfinite(axes).all() or scale <= 0 or not np.allclose(
        (axes / scale) @ (axes / scale).T, np.eye(3), atol=1e-6,
    ):
        raise ValueError('Bake nonuniform transform scales and shear before converting.')
    units = UsdGeom.GetStageMetersPerUnit(stage)
    if not np.isfinite(units) or units <= 0:
        raise ValueError('Stage metersPerUnit must be finite and positive.')
    points = np.asarray([
        tuple(transform.Transform(Gf.Vec3d(*point))) for point in positions
    ]) * units
    if UsdGeom.GetStageUpAxis(stage) == 'Z':
        points = np.column_stack((points[:, 0], points[:, 2], -points[:, 1]))
    if not np.isfinite(points).all():
        raise ValueError('Transformed groom positions must be finite.')
    radius = width * (scale * units * .5)
    offsets, out_points, out_radii = [0], [], []
    vertex, varying = 0, 0
    for curve, (vertex_count, segment_count) in enumerate(zip(count, segments)):
        for segment in range(segment_count):
            steps = 1 if curve_type == 'linear' else subdivisions
            for sample in range(steps + (segment == segment_count - 1)):
                t = sample / steps
                if curve_type == 'linear':
                    base = vertex + segment
                    blend = np.array([1 - t, t])
                else:
                    base = vertex + (3 if basis == 'bezier' else 1) * segment
                    blend = np.array(cubic_weights(basis, t))
                if base + len(blend) > vertex + vertex_count:
                    raise ValueError('Curve segments exceed authored control points.')
                selection = slice(base, base + len(blend))
                out_points.append(blend @ points[selection])
                if interpolation == 'vertex':
                    value = blend @ radius[selection]
                elif interpolation == 'varying':
                    index = varying + segment
                    value = (1 - t) * radius[index] + t * radius[index + 1]
                else:
                    value = radius[curve if interpolation == 'uniform' else 0]
                out_radii.append(max(0.0, value))
        vertex += vertex_count
        varying += segment_count + 1
        offsets.append(len(out_points))
    return (
        np.asarray(offsets, dtype='<u4'),
        np.asarray(out_points, dtype='<f4'),
        np.asarray(out_radii, dtype='<f4'),
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('destination', type=Path)
    parser.add_argument('--prim')
    parser.add_argument('--metadata', type=Path)
    parser.add_argument('--time', type=float)
    parser.add_argument('--subdivisions', type=int, default=5)
    argv = sys.argv[sys.argv.index('--') + 1:] if '--' in sys.argv else sys.argv[1:]
    args = parser.parse_args(argv)
    if not 1 <= args.subdivisions <= 64:
        parser.error('subdivisions must be between 1 and 64')
    stage = Usd.Stage.Open(str(args.source.resolve()))
    curves = [
        UsdGeom.BasisCurves(prim) for prim in stage.Traverse()
        if prim.IsA(UsdGeom.BasisCurves) and (args.prim is None or str(prim.GetPath()) == args.prim)
    ]
    if len(curves) != 1:
        parser.error('Select exactly one BasisCurves prim using --prim')
    time = Usd.TimeCode.Default() if args.time is None else Usd.TimeCode(args.time)
    offsets, points, radii = read_curves(stage, curves[0], time, args.subdivisions)
    pack_engine_space(args.destination, offsets, points, radii)
    if args.metadata:
        metadata = read_metadata(curves[0], time, len(offsets) - 1)
        args.metadata.write_text(json.dumps(metadata, separators=(',', ':')) + '\n')
    print(f'Packed {len(offsets) - 1:,} USD curves with {len(points):,} points')


if __name__ == '__main__':
    main()

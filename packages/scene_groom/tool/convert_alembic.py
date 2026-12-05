"""Pack a single static Blender Curves object read from an Alembic file."""
import argparse
import gzip
import json
import struct
import sys
from pathlib import Path

import bpy
import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from coat_density import packed_depths


def read_curves(obj):
    if obj.type != 'CURVES':
        raise ValueError(f'Expected a Curves object, got {obj.type}')
    data = obj.data
    offsets = np.empty(len(data.curves) + 1, dtype='<u4')
    offsets[0] = 0
    np.cumsum([len(curve.points) for curve in data.curves], out=offsets[1:])
    if len(offsets) < 2 or np.any(np.diff(offsets) < 2):
        raise ValueError('Expected curves with at least two points')
    xyz = np.empty((len(data.points), 3), dtype=np.float32)
    data.attributes['position'].data.foreach_get('vector', xyz.ravel())
    radius = data.attributes.get('radius')
    if radius is None or radius.data_type != 'FLOAT' or radius.domain != 'POINT':
        raise ValueError('This sample requires a per-point Alembic width')
    widths = np.empty(len(data.points), dtype=np.float32)
    radius.data.foreach_get('value', widths)
    matrix = np.asarray(obj.matrix_world, dtype=np.float32)
    scale = np.linalg.norm(matrix[:3, :3], axis=0)
    if not np.allclose(scale, scale[0]):
        raise ValueError('This sample requires a uniform object scale')
    points = xyz @ matrix[:3, :3].T + matrix[:3, 3]
    widths *= scale[0]
    if not np.isfinite(points).all() or not np.isfinite(widths).all() or np.any(widths < 0):
        raise ValueError('Invalid strand coordinates or widths')
    return offsets, points, widths


def import_groom(path):
    existing = set(bpy.context.scene.objects)
    bpy.ops.wm.alembic_import(filepath=str(path), as_background_job=False)
    imported = set(bpy.context.scene.objects) - existing
    curves = [obj for obj in imported if obj.type == 'CURVES']
    if len(curves) != 1:
        raise ValueError(f'Expected exactly one Curves object, got {len(curves)}')
    return curves[0]


def read_metadata(obj):
    attrs = obj.data.attributes
    curves = len(obj.data.curves)
    result = {'version': 1, 'strandIds': list(range(curves))}
    for key, names in {
        'strandIds': ('groom_id', 'id'),
        'groupIds': ('groom_group_id',),
        'guideIds': ('groom_closest_guides', 'guide_curve_index', 'groom_guide_id'),
    }.items():
        for name in names:
            attribute = attrs.get(name)
            if attribute is None or attribute.domain != 'CURVE' or attribute.data_type != 'INT':
                continue
            values = np.empty(curves, dtype=np.int32)
            attribute.data.foreach_get('value', values)
            if key == 'strandIds' and (
                np.any(values < 0) or len(np.unique(values)) != curves
            ):
                continue
            result[key] = values.tolist()
            break
    for name in ('groom_root_uv', 'surface_uv_coordinate'):
        attribute = attrs.get(name)
        if attribute is None or attribute.domain != 'CURVE':
            continue
        if attribute.data_type == 'FLOAT2':
            uv = np.empty(curves * 2, dtype=np.float32)
            attribute.data.foreach_get('vector', uv)
        elif attribute.data_type == 'FLOAT_VECTOR':
            uv = np.empty(curves * 3, dtype=np.float32)
            attribute.data.foreach_get('vector', uv)
            uv = uv.reshape(-1, 3)[:, :2].ravel()
        else:
            continue
        result['rootUvs'] = uv.tolist()
        break
    return result


def pack(path, curves):
    offsets, positions, radii = curves
    # Convert Blender's Z-up coordinates to Y-up with a proper rotation.
    engine_points = np.column_stack((positions[:, 0], positions[:, 2], -positions[:, 1]))
    pack_engine_space(path, offsets, engine_points, radii)


def pack_engine_space(path, offsets, positions, radii):
    data = np.column_stack((positions, radii))
    depths = packed_depths(data[:, :3], radii, offsets)
    print(f'Optical depth range: {depths.min() / 8192:.3f}–{depths.max() / 8192:.3f}')
    with path.open('wb') as file:
        with gzip.GzipFile(fileobj=file, mode='wb', filename='', mtime=0) as out:
            out.write(struct.pack('<4sII', b'STR2', len(offsets) - 1, len(data)))
            out.write(offsets.tobytes())
            out.write(data.astype('<f4', copy=False).tobytes())
            out.write(depths.tobytes())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('destination', type=Path)
    parser.add_argument('--metadata', type=Path)
    args = parser.parse_args(sys.argv[sys.argv.index('--') + 1:])
    bpy.ops.wm.read_factory_settings(use_empty=True)
    obj = import_groom(args.source.resolve())
    curves = read_curves(obj)
    pack(args.destination, curves)
    if args.metadata:
        args.metadata.write_text(json.dumps(read_metadata(obj), separators=(',', ':')) + '\n')
    print(f'Packed {len(curves[0]) - 1:,} curves with {len(curves[1]):,} points from {args.source.name}')

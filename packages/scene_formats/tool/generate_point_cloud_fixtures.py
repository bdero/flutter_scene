#!/usr/bin/env python3
"""Writes the point cloud fixtures the reader tests decode.

One small cloud in each format and variant the readers handle, written here
from the formats' published layouts, plus what a correct reader returns for
it. The writers share no code with the Dart readers. Run from the package
root, then commit `test/fixtures/point_cloud/` and the generated
`test/support/point_cloud_fixtures.g.dart`, which embeds the files for the
tests that run in a browser.

Needs numpy.
"""

import base64
import json
import os
import struct

import numpy as np

OUT = os.path.join("test", "fixtures", "point_cloud")

# Survey-sized coordinates, which a 32-bit float cannot hold to the
# millimeter, so the readers must recenter in double precision.
BASE = np.array([500000.0, 4500000.0, 120.0])
rng = np.random.default_rng(31)
COUNT = 40
XYZ = BASE + np.round(rng.uniform(-5.0, 5.0, size=(COUNT, 3)), 3)
RGB = rng.integers(0, 256, size=(COUNT, 3))
INTENSITY = rng.integers(0, 65536, size=COUNT)


def expected(name, xyz, rgb=None, intensity=None, z_up=False, source=None,
             stride=1):
    """What a reader returns: recentered float32 positions, Y-up."""
    xyz = xyz[::stride]
    origin = (xyz.min(axis=0) + xyz.max(axis=0)) / 2
    local = (xyz - origin).astype(np.float32)
    if z_up:
        local = np.stack([local[:, 0], local[:, 2], -local[:, 1]], axis=1)
        origin = np.array([origin[0], origin[2], -origin[1]])
    return {
        "count": len(xyz),
        "sourceCount": source if source is not None else len(xyz) * stride,
        "origin": [float(v) for v in origin],
        "positions": [float(v) for v in local.reshape(-1)],
        "colors": None if rgb is None else [int(v) for v in
                                            rgb[::stride].reshape(-1)],
        "intensities": None if intensity is None else [
            float(np.float32(v)) for v in intensity[::stride]],
    }


def las(version_minor, point_format, wide_color, extra_bytes=0):
    scale = np.array([0.001, 0.001, 0.001])
    offset = BASE.copy()
    ints = np.round((XYZ - offset) / scale).astype(np.int64)
    header_size = 375 if version_minor >= 4 else 227
    color_at = {2: 20, 3: 28, 7: 30}[point_format]
    record = {2: 26, 3: 34, 7: 36}[point_format] + extra_bytes
    points = bytearray()
    for i in range(COUNT):
        row = bytearray(record)
        struct.pack_into("<iiiH", row, 0, int(ints[i, 0]), int(ints[i, 1]),
                         int(ints[i, 2]), int(INTENSITY[i]))
        color = RGB[i] * 257 if wide_color else RGB[i]
        struct.pack_into("<HHH", row, color_at, *[int(c) for c in color])
        points += row
    header = bytearray(header_size)
    header[0:4] = b"LASF"
    header[24] = 1
    header[25] = version_minor
    struct.pack_into("<H", header, 94, header_size)
    struct.pack_into("<I", header, 96, header_size)
    header[104] = point_format
    struct.pack_into("<H", header, 105, record)
    # A 1.4 file with a modern point format leaves the legacy count at zero.
    struct.pack_into("<I", header, 107, 0 if version_minor >= 4 else COUNT)
    struct.pack_into("<ddd", header, 131, *scale)
    struct.pack_into("<ddd", header, 155, *offset)
    world = ints * scale + offset
    struct.pack_into("<dddddd", header, 179,
                     world[:, 0].max(), world[:, 0].min(),
                     world[:, 1].max(), world[:, 1].min(),
                     world[:, 2].max(), world[:, 2].min())
    if version_minor >= 4:
        struct.pack_into("<Q", header, 247, COUNT)
    return bytes(header + points), world


def lzf(data):
    """LZF with back-references, the layout PCD's compressed mode stores."""
    out = bytearray()
    literals = bytearray()
    table = {}

    def flush():
        while literals:
            chunk = literals[:32]
            out.append(len(chunk) - 1)
            out.extend(chunk)
            del literals[:32]

    i = 0
    while i < len(data):
        key = bytes(data[i:i + 3])
        j = table.get(key) if len(key) == 3 else None
        table[key] = i
        if j is not None and i - j <= 8192:
            length = 3
            while (i + length < len(data) and length < 264 and
                   data[j + length] == data[i + length]):
                length += 1
            flush()
            off = i - j - 1
            run = length - 2
            if run < 7:
                out.append((run << 5) | (off >> 8))
            else:
                out.append((7 << 5) | (off >> 8))
                out.append(run - 7)
            out.append(off & 0xFF)
            i += length
        else:
            literals.append(data[i])
            i += 1
    flush()
    return bytes(out)


def pcd(mode):
    # A local cloud here, since PCD stores 32-bit floats.
    xyz = (XYZ - BASE).astype(np.float32)
    packed = (RGB[:, 0] << 16) | (RGB[:, 1] << 8) | RGB[:, 2]
    intensity = (INTENSITY / 65535.0).astype(np.float32)
    # One point the scanner could not measure, which readers drop.
    nan_row = 7
    header = ["# .PCD v0.7 - Point Cloud Data file format", "VERSION 0.7"]
    if mode == "ascii":
        header += ["FIELDS x y z rgb intensity", "SIZE 4 4 4 4 4",
                   "TYPE F F F F F", "COUNT 1 1 1 1 1"]
    else:
        # With a padding field, which the compressed stream leaves out.
        header += ["FIELDS x y z _ rgb intensity", "SIZE 4 4 4 1 4 4",
                   "TYPE F F F U U F", "COUNT 1 1 1 4 1 1"]
    header += [f"WIDTH {COUNT}", "HEIGHT 1", "VIEWPOINT 0 0 0 1 0 0 0",
               f"POINTS {COUNT}", f"DATA {mode}", ""]
    text = "\n".join(header).encode()
    stored = xyz.copy()
    stored[nan_row] = np.nan
    if mode == "ascii":
        lines = []
        for i in range(COUNT):
            # The packed color printed as the float with the same bits.
            as_float = struct.unpack("<f", struct.pack("<I", int(packed[i])))[0]
            position = " ".join("nan" if np.isnan(v) else repr(float(v))
                                for v in stored[i])
            lines.append(f"{position} {as_float!r} {float(intensity[i])!r}")
        body = ("\n".join(lines) + "\n").encode()
    else:
        rows = b"".join(
            struct.pack("<fff4xIf", *[float(v) for v in stored[i]],
                        int(packed[i]), float(intensity[i]))
            for i in range(COUNT))
        if mode == "binary":
            body = rows
        else:
            planes = (stored[:, 0].astype("<f4").tobytes() +
                      stored[:, 1].astype("<f4").tobytes() +
                      stored[:, 2].astype("<f4").tobytes() +
                      packed.astype("<u4").tobytes() +
                      intensity.astype("<f4").tobytes())
            compressed = lzf(planes)
            body = struct.pack("<II", len(compressed), len(planes)) + compressed
    keep = np.arange(COUNT) != nan_row
    return text + body, xyz[keep].astype(np.float64), RGB[keep], intensity[keep]


def xyz_text():
    lines = ["// x y z intensity r g b", str(COUNT)]
    for i in range(COUNT):
        position = " ".join(f"{v:.3f}" for v in XYZ[i])
        color = " ".join(str(int(c)) for c in RGB[i])
        lines.append(f"{position} {int(INTENSITY[i])} {color}")
    return ("\n".join(lines) + "\n").encode()


def ply_binary():
    header = ["ply", "format binary_little_endian 1.0",
              f"element vertex {COUNT}", "property double x",
              "property double y", "property double z",
              "property uchar red", "property uchar green",
              "property uchar blue", "end_header", ""]
    body = b"".join(struct.pack("<dddBBB", *[float(v) for v in XYZ[i]],
                                *[int(c) for c in RGB[i]])
                    for i in range(COUNT))
    return "\n".join(header).encode() + body


def main():
    os.makedirs(OUT, exist_ok=True)
    files = {}
    expectations = {}

    data, world = las(2, 2, wide_color=True)
    files["points_12.las"] = data
    expectations["points_12.las"] = expected(
        "las", world, RGB, INTENSITY / 65535.0, z_up=True)
    # Thinned to a budget of 15, every third point.
    expectations["points_12.las#budget"] = expected(
        "las", world, RGB, INTENSITY / 65535.0, z_up=True, source=COUNT,
        stride=3)

    data, world = las(4, 7, wide_color=False, extra_bytes=2)
    files["points_14.las"] = data
    expectations["points_14.las"] = expected(
        "las", world, RGB, INTENSITY / 65535.0, z_up=True)

    for mode in ("ascii", "binary", "binary_compressed"):
        data, xyz, rgb, intensity = pcd(mode)
        files[f"points_{mode}.pcd"] = data
        expectations[f"points_{mode}.pcd"] = expected("pcd", xyz, rgb,
                                                      intensity)

    files["points.xyz"] = xyz_text()
    expectations["points.xyz"] = expected(
        "xyz", XYZ, RGB, INTENSITY / INTENSITY.max(), z_up=True)

    files["points.ply"] = ply_binary()
    expectations["points.ply"] = expected("ply", XYZ, RGB)

    # A compressed file is refused by name, not misread.
    laz = bytearray(files["points_12.las"])
    laz[104] |= 0x80
    files["points.laz"] = bytes(laz)

    for name, data in files.items():
        with open(os.path.join(OUT, name), "wb") as f:
            f.write(data)
    with open(os.path.join(OUT, "expected.json"), "w") as f:
        json.dump(expectations, f, indent=1)
        f.write("\n")

    lines = [
        "// GENERATED by tool/generate_point_cloud_fixtures.py from the",
        "// files in test/fixtures/point_cloud. Do not edit. Holds each",
        "// fixture as base64 for the tests that run without a file system.",
        "",
        "// dart format off",
        "",
        "/// The point cloud fixtures by file name.",
        "const Map<String, String> kPointCloudFixtures = {",
    ]
    for name in sorted(os.listdir(OUT)):
        with open(os.path.join(OUT, name), "rb") as f:
            encoded = base64.b64encode(f.read()).decode()
        lines.append(f"  '{name}':")
        for start in range(0, len(encoded), 76):
            lines.append(f"      '{encoded[start:start + 76]}'")
        lines[-1] += ","
    lines += ["};", ""]
    with open(os.path.join("test", "support", "point_cloud_fixtures.g.dart"),
              "w") as f:
        f.write("\n".join(lines))


if __name__ == "__main__":
    main()

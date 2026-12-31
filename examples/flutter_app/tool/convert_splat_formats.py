#!/usr/bin/env python3
"""Rewrites a fetched .splat capture in the other splat formats.

The Gaussian Splats example offers each file this writes beside the capture
it came from, so one capture can be opened as SPZ, compressed PLY, SOG and
glTF. Run tool/fetch_splat_asset.sh first, then, from examples/flutter_app:

    python3 tool/convert_splat_formats.py assets_src/strawberry.splat

Writes <name>.spz, <name>.compressed.ply, <name>.sog and <name>_splats.glb
next to the input, all ignored by git. --max-splats thins the capture first
(the default keeps the bundled files small); 0 keeps every splat.

Needs numpy. SOG also needs Pillow with WebP support, and is skipped
without it.
"""

import argparse
import gzip
import io
import json
import math
import os
import struct
import zipfile

import numpy as np

SH_C0 = 0.28209479177387814
SQRT2 = math.sqrt(2.0)


def read_splat(path, max_splats):
    record = np.dtype([("position", "<f4", 3), ("scale", "<f4", 3),
                       ("rgba", "u1", 4), ("rotation", "u1", 4)])
    data = np.fromfile(path, dtype=record)
    if max_splats and len(data) > max_splats:
        data = data[::math.ceil(len(data) / max_splats)]
    wxyz = (data["rotation"].astype(np.float64) - 128.0) / 128.0
    wxyz /= np.maximum(np.linalg.norm(wxyz, axis=1, keepdims=True), 1e-12)
    return {
        "count": len(data),
        "positions": data["position"].astype(np.float64),
        "log_scales": np.log(np.maximum(data["scale"].astype(np.float64),
                                        1e-12)),
        "wxyz": wxyz,
        # The stored color already holds the degree-0 term.
        "dc": (data["rgba"][:, :3] / 255.0 - 0.5) / SH_C0,
        "alpha": data["rgba"][:, 3] / 255.0,
    }


def smallest_three(q, bits, signed_magnitude):
    """Packs unit quaternions [n, 4], largest component dropped.

    Returns the index of the dropped component and the three kept ones, in
    their order, quantized to [bits] bits each.
    """
    largest = np.abs(q).argmax(axis=1)
    rows = np.arange(len(q))
    q = q * np.where(q[rows, largest] < 0, -1.0, 1.0)[:, None]
    keep = np.array([[c for c in range(4) if c != l] for l in range(4)])
    kept = q[rows[:, None], keep[largest]]
    top = (1 << bits) - 1
    if signed_magnitude:
        # A sign bit above a magnitude over sqrt(1/2).
        magnitude = np.floor((top >> 1) * (np.abs(kept) / math.sqrt(0.5)) +
                             0.5).astype(np.int64)
        fields = ((kept < 0).astype(np.int64) << (bits - 1)) | magnitude
    else:
        fields = np.clip(np.round((kept * SQRT2 * 0.5 + 0.5) * top), 0,
                         top).astype(np.int64)
    return largest, fields


def write_spz(path, s):
    n = s["count"]
    fixed = np.round(s["positions"] * 4096.0).astype("<i4")
    positions = fixed.reshape(-1, 1).view(np.uint8).reshape(-1, 4)[:, :3]
    alphas = np.clip(np.round(s["alpha"] * 255.0), 0, 255).astype(np.uint8)
    colors = np.clip(np.round(s["dc"] * (0.15 * 255.0) + 127.5), 0,
                     255).astype(np.uint8)
    scales = np.clip(np.round((s["log_scales"] + 10.0) * 16.0), 0,
                     255).astype(np.uint8)
    xyzw = s["wxyz"][:, [1, 2, 3, 0]]
    largest, fields = smallest_three(xyzw, 10, signed_magnitude=True)
    packed = ((largest.astype(np.int64) << 30) | (fields[:, 0] << 20) |
              (fields[:, 1] << 10) | fields[:, 2]).astype("<u4")
    header = struct.pack("<IIIBBBB", 0x5053474E, 3, n, 0, 12, 0, 0)
    body = (positions.tobytes() + alphas.tobytes() + colors.tobytes() +
            scales.tobytes() + packed.tobytes())
    with open(path, "wb") as f:
        f.write(gzip.compress(header + body, compresslevel=6, mtime=0))


def write_compressed_ply(path, s):
    n = s["count"]
    chunks = math.ceil(n / 256)
    pad = chunks * 256 - n

    def chunked(values):
        padded = np.concatenate([values, np.repeat(values[-1:], pad, axis=0)])
        return padded.reshape(chunks, 256, -1)

    color = s["dc"] * SH_C0 + 0.5
    bounds = []
    words = []
    for values, bits in ((s["positions"], (11, 10, 11)),
                         (np.clip(s["log_scales"], -20, 20), (11, 10, 11)),
                         (color, (8, 8, 8))):
        grouped = chunked(values)
        lo = grouped.min(axis=1).astype(np.float32)
        hi = grouped.max(axis=1).astype(np.float32)
        bounds += [lo, hi]
        span = np.where(hi > lo, hi - lo, 1.0).astype(np.float64)
        unit = (grouped - lo[:, None, :]) / span[:, None, :]
        quantized = [np.clip(np.round(unit[..., a] * ((1 << b) - 1)), 0,
                             (1 << b) - 1).astype(np.int64)
                     for a, b in enumerate(bits)]
        words.append([q.reshape(-1)[:n] for q in quantized])
    position = (words[0][0] << 21) | (words[0][1] << 11) | words[0][2]
    scale = (words[1][0] << 21) | (words[1][1] << 11) | words[1][2]
    alpha = np.clip(np.round(s["alpha"] * 255.0), 0, 255).astype(np.int64)
    packed_color = ((words[2][0] << 24) | (words[2][1] << 16) |
                    (words[2][2] << 8) | alpha)
    largest, fields = smallest_three(s["wxyz"], 10, signed_magnitude=False)
    rotation = ((largest.astype(np.int64) << 30) | (fields[:, 0] << 20) |
                (fields[:, 1] << 10) | fields[:, 2])
    vertex = np.stack([position, rotation, scale, packed_color],
                      axis=1).astype("<u4")
    chunk = np.concatenate(bounds, axis=1).astype("<f4")
    names = ["min_x", "min_y", "min_z", "max_x", "max_y", "max_z",
             "min_scale_x", "min_scale_y", "min_scale_z",
             "max_scale_x", "max_scale_y", "max_scale_z",
             "min_r", "min_g", "min_b", "max_r", "max_g", "max_b"]
    header = ["ply", "format binary_little_endian 1.0",
              f"element chunk {chunks}"]
    header += [f"property float {name}" for name in names]
    header += [f"element vertex {n}", "property uint packed_position",
               "property uint packed_rotation", "property uint packed_scale",
               "property uint packed_color", "end_header", ""]
    with open(path, "wb") as f:
        f.write("\n".join(header).encode())
        f.write(chunk.tobytes())
        f.write(vertex.tobytes())


def write_sog(path, s):
    try:
        from PIL import Image
    except ImportError:
        print(f"skipping {path}: Pillow is not installed")
        return
    n = s["count"]
    width = math.ceil(math.sqrt(n) / 4) * 4
    height = math.ceil(n / width / 4) * 4

    def webp(rgb, alpha=None):
        pixels = np.zeros((width * height, 4), dtype=np.uint8)
        pixels[:, 3] = 255
        pixels[:n, :3] = rgb
        if alpha is not None:
            pixels[:n, 3] = alpha
        out = io.BytesIO()
        Image.fromarray(pixels.reshape(height, width, 4), "RGBA").save(
            out, "WEBP", lossless=True, exact=True, quality=80)
        return out.getvalue()

    def codebook(values):
        lo, hi = float(values.min()), float(values.max())
        index = np.clip(np.round((values - lo) / max(hi - lo, 1e-12) * 255.0),
                        0, 255).astype(np.uint8)
        return list(np.linspace(lo, hi, 256)), index

    logged = np.sign(s["positions"]) * np.log(np.abs(s["positions"]) + 1.0)
    mins, maxs = logged.min(axis=0), logged.max(axis=0)
    q = np.clip(np.round((logged - mins) / np.maximum(maxs - mins, 1e-12) *
                         65535.0), 0, 65535).astype(np.int64)
    scale_book, scale_index = codebook(s["log_scales"])
    color_book, color_index = codebook(s["dc"])
    largest, fields = smallest_three(s["wxyz"], 8, signed_magnitude=False)
    meta = {
        "version": 2,
        "count": n,
        "means": {"mins": list(map(float, mins)),
                  "maxs": list(map(float, maxs)),
                  "files": ["means_l.webp", "means_u.webp"]},
        "scales": {"codebook": scale_book, "files": ["scales.webp"]},
        "quats": {"files": ["quats.webp"]},
        "sh0": {"codebook": color_book, "files": ["sh0.webp"]},
    }
    files = {
        "meta.json": json.dumps(meta).encode(),
        "means_l.webp": webp(q & 255),
        "means_u.webp": webp(q >> 8),
        "scales.webp": webp(scale_index),
        "quats.webp": webp(fields, 252 + largest),
        "sh0.webp": webp(color_index,
                         np.clip(np.round(s["alpha"] * 255.0), 0, 255)),
    }
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as archive:
        for name, data in files.items():
            archive.writestr(name, data)


def write_glb(path, s):
    n = s["count"]
    binary = bytearray()
    views = []
    accessors = []

    def add(array, component, kind, normalized=False):
        binary.extend(b"\0" * (-len(binary) % 4))
        data = array.tobytes()
        views.append({"buffer": 0, "byteOffset": len(binary),
                      "byteLength": len(data)})
        binary.extend(data)
        accessor = {"bufferView": len(views) - 1, "componentType": component,
                    "count": n, "type": kind}
        if normalized:
            accessor["normalized"] = True
        accessors.append(accessor)
        return len(accessors) - 1

    positions = s["positions"].astype("<f4")
    xyzw = s["wxyz"][:, [1, 2, 3, 0]]
    prefix = "KHR_gaussian_splatting:"
    attributes = {
        "POSITION": add(positions, 5126, "VEC3"),
        prefix + "ROTATION": add(
            np.round(xyzw * 32767.0).astype("<i2"), 5122, "VEC4", True),
        prefix + "SCALE": add(np.exp(s["log_scales"]).astype("<f4"), 5126,
                              "VEC3"),
        prefix + "OPACITY": add(
            np.clip(np.round(s["alpha"] * 255.0), 0, 255).astype(np.uint8),
            5121, "SCALAR", True),
        prefix + "SH_DEGREE_0_COEF_0": add(s["dc"].astype("<f4"), 5126,
                                           "VEC3"),
    }
    accessors[0]["min"] = [float(v) for v in positions.min(axis=0)]
    accessors[0]["max"] = [float(v) for v in positions.max(axis=0)]
    binary.extend(b"\0" * (-len(binary) % 4))
    document = {
        "asset": {"version": "2.0"},
        "extensionsUsed": ["KHR_gaussian_splatting"],
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0}],
        "meshes": [{"primitives": [{
            "mode": 0,
            "attributes": attributes,
            "extensions": {"KHR_gaussian_splatting": {
                "kernel": "ellipse",
                "colorSpace": "srgb_rec709_display",
            }},
        }]}],
        "accessors": accessors,
        "bufferViews": views,
        "buffers": [{"byteLength": len(binary)}],
    }
    text = json.dumps(document, separators=(",", ":")).encode()
    text += b" " * (-len(text) % 4)
    body = (struct.pack("<II", len(text), 0x4E4F534A) + text +
            struct.pack("<II", len(binary), 0x004E4942) + bytes(binary))
    with open(path, "wb") as f:
        f.write(struct.pack("<4sII", b"glTF", 2, 12 + len(body)) + body)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("splat", help="a .splat capture")
    parser.add_argument("--max-splats", type=int, default=400000,
                        help="thin the capture to about this many, 0 for all")
    parser.add_argument("--suffix", default="",
                        help="added to each output's base name")
    args = parser.parse_args()
    splats = read_splat(args.splat, args.max_splats)
    base = os.path.splitext(args.splat)[0] + args.suffix
    for path, write in ((base + ".spz", write_spz),
                        (base + ".compressed.ply", write_compressed_ply),
                        (base + ".sog", write_sog),
                        (base + "_splats.glb", write_glb)):
        write(path, splats)
        if os.path.exists(path):
            megabytes = os.path.getsize(path) / 1e6
            print(f"{path}  {splats['count']} splats, {megabytes:.1f} MB")


if __name__ == "__main__":
    main()

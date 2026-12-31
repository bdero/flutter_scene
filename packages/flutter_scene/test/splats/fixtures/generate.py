#!/usr/bin/env python3
"""Writes the splat format fixtures the decode tests read.

Each fixture is a small file in one splat format, written here from the
format's published layout, beside an `.expected` file holding what a correct
decoder returns for it (the quantized values pushed back through the format's
decode formulas). The encoders here share no code with the engine's decoders,
so a decoder that misreads a layout fails against them.

Needs numpy, Pillow with WebP support, and zstandard. Run from this
directory, then commit the files it writes, including `splat_fixtures.g.dart`,
which embeds them for the tests that run in a browser.
"""

import base64
import gzip
import io
import json
import math
import struct
import zipfile

import numpy as np
import zstandard
from PIL import Image

SH_C0 = 0.28209479177387814
SQRT2 = math.sqrt(2.0)
REST = {0: 0, 1: 3, 2: 8, 3: 15, 4: 24}


def truth(count, degree, seed):
    """Random splats in training space: log scales, logit opacity, raw DC."""
    rng = np.random.default_rng(seed)
    q = rng.normal(size=(count, 4))
    q /= np.linalg.norm(q, axis=1, keepdims=True)
    logits = rng.uniform(-2.0, 4.0, size=count)
    # One splat too faint to keep, so every fixture exercises the cull.
    logits[count // 2] = -9.0
    return {
        "count": count,
        "degree": degree,
        "positions": rng.uniform(-3.0, 3.0, size=(count, 3)),
        "log_scales": rng.uniform(-5.0, -1.0, size=(count, 3)),
        "rotations": q,  # x, y, z, w
        "dc": rng.uniform(-1.5, 1.5, size=(count, 3)),
        "logits": logits,
        # [splat][coefficient][channel]
        "sh": rng.uniform(-0.9, 0.9, size=(count, REST[degree], 3)),
    }


def sigmoid(x):
    return 1.0 / (1.0 + np.exp(-x))


def normalized(q):
    return q / np.linalg.norm(q, axis=1, keepdims=True)


def write_expected(name, positions, scales, rotations, colors, opacities, sh,
                   file_degree):
    """The decoder's output: culled at 1/255 and cut to SH degree 2."""
    degree = min(file_degree, 2)
    kept = REST[degree]
    keep = opacities.astype(np.float32) >= 1.0 / 255.0
    out = io.BytesIO()
    out.write(b"FSX1")
    out.write(struct.pack("<II", int(keep.sum()), degree))
    for array in (positions, scales, rotations, colors, opacities):
        out.write(np.ascontiguousarray(array[keep], dtype="<f4").tobytes())
    if kept:
        out.write(np.ascontiguousarray(sh[keep][:, :kept, :],
                                       dtype="<f4").tobytes())
    with open(name + ".expected", "wb") as f:
        f.write(out.getvalue())


# ---------------------------------------------------------------- SPZ


def spz_arrays(t, version):
    n = t["count"]
    fixed = np.round(t["positions"] * 4096.0).astype(np.int64)
    positions = bytearray()
    for v in fixed.reshape(-1):
        positions += struct.pack("<i", int(v))[:3]
    alphas = np.clip(np.round(sigmoid(t["logits"]) * 255.0), 0,
                     255).astype(np.uint8)
    colors = np.clip(np.round(t["dc"] * (0.15 * 255.0) + 0.5 * 255.0), 0,
                     255).astype(np.uint8)
    scales = np.clip(np.round((t["log_scales"] + 10.0) * 16.0), 0,
                     255).astype(np.uint8)
    sh = np.clip(np.round(t["sh"] * 128.0 + 128.0), 0, 255).astype(np.uint8)

    rotations = bytearray()
    decoded_q = np.zeros((n, 4))
    for i in range(n):
        q = t["rotations"][i].copy()
        if version >= 3:
            largest = int(np.argmax(np.abs(q)))
            negate = q[largest] < 0
            comp = largest
            for c in range(4):
                if c == largest:
                    continue
                negbit = int((q[c] < 0) != negate)
                mag = int(511.0 * (abs(q[c]) / math.sqrt(0.5)) + 0.5)
                comp = (comp << 10) | (negbit << 9) | mag
            rotations += struct.pack("<I", comp)
            # Decode.
            rest = comp
            total = 0.0
            for c in range(3, -1, -1):
                if c == largest:
                    continue
                mag = rest & 511
                neg = (rest >> 9) & 1
                rest >>= 10
                value = math.sqrt(0.5) * mag / 511.0
                decoded_q[i, c] = -value if neg else value
                total += value * value
            decoded_q[i, largest] = math.sqrt(max(0.0, 1.0 - total))
        else:
            if q[3] < 0:
                q = -q
            b = np.clip(np.round((q[:3] + 1.0) * 127.5), 0,
                        255).astype(np.uint8)
            rotations += bytes(b)
            xyz = b / 127.5 - 1.0
            decoded_q[i, :3] = xyz
            decoded_q[i, 3] = math.sqrt(max(0.0, 1.0 - float(xyz @ xyz)))

    expected = dict(
        positions=fixed / 4096.0,
        scales=np.exp(scales / 16.0 - 10.0),
        rotations=normalized(decoded_q),
        colors=0.5 + SH_C0 * ((colors / 255.0 - 0.5) / 0.15),
        opacities=alphas / 255.0,
        sh=(sh.astype(np.float64) - 128.0) / 128.0,
    )
    streams = [bytes(positions), alphas.tobytes(), colors.tobytes(),
               scales.tobytes(), bytes(rotations), sh.tobytes()]
    return streams, expected


def write_spz(name, t, version):
    streams, expected = spz_arrays(t, version)
    if version <= 3:
        header = struct.pack("<IIIBBBB", 0x5053474E, version, t["count"],
                             t["degree"], 12, 0, 0)
        data = gzip.compress(header + b"".join(streams), mtime=0)
    else:
        present = [s for s in streams if s]
        header = struct.pack("<IIIBBBBI12x", 0x5053474E, 4, t["count"],
                             t["degree"], 12, 0, len(present), 32)
        frames = [zstandard.ZstdCompressor(level=3).compress(s)
                  for s in present]
        toc = b"".join(struct.pack("<QQ", len(f), len(s))
                       for f, s in zip(frames, present))
        data = header + toc + b"".join(frames)
    with open(name, "wb") as f:
        f.write(data)
    write_expected(name, file_degree=t["degree"], **expected)
    return data


# ------------------------------------------------------ compressed PLY


def write_compressed_ply(name, t, color_bounds=True):
    n = t["count"]
    chunks = math.ceil(n / 256)
    color = t["dc"] * SH_C0 + 0.5
    alpha = sigmoid(t["logits"])
    chunk_rows = bytearray()
    vertex_rows = bytearray()
    exp_pos = np.zeros((n, 3))
    exp_scale = np.zeros((n, 3))
    exp_color = np.zeros((n, 3))
    exp_alpha = np.zeros(n)
    exp_q = np.zeros((n, 4))

    def lerp(a, b, u):
        return a * (1.0 - u) + b * u

    for c in range(chunks):
        sl = slice(c * 256, min(n, (c + 1) * 256))
        bounds = []
        for src in (t["positions"][sl], t["log_scales"][sl]):
            bounds += list(src.min(axis=0)) + list(src.max(axis=0))
        if color_bounds:
            bounds += list(color[sl].min(axis=0)) + list(color[sl].max(axis=0))
        bounds = np.array(bounds, dtype=np.float32)
        chunk_rows += bounds.tobytes()
        for i in range(sl.start, sl.stop):
            words = []
            for k, (src, dst) in enumerate(((t["positions"], exp_pos),
                                            (t["log_scales"], exp_scale))):
                lo = bounds[k * 6:k * 6 + 3].astype(np.float64)
                hi = bounds[k * 6 + 3:k * 6 + 6].astype(np.float64)
                u = []
                for axis, bits in enumerate((11, 10, 11)):
                    span = hi[axis] - lo[axis]
                    f = 0.0 if span == 0 else (src[i, axis] - lo[axis]) / span
                    u.append(int(min(max(round(f * ((1 << bits) - 1)), 0),
                                     (1 << bits) - 1)))
                words.append((u[0] << 21) | (u[1] << 11) | u[2])
                value = np.array([lerp(lo[0], hi[0], u[0] / 2047.0),
                                  lerp(lo[1], hi[1], u[1] / 1023.0),
                                  lerp(lo[2], hi[2], u[2] / 2047.0)])
                dst[i] = np.exp(value) if k == 1 else value

            # Rotation, smallest three over (w, x, y, z).
            q = t["rotations"][i]
            a = np.array([q[3], q[0], q[1], q[2]])
            largest = int(np.argmax(np.abs(a)))
            if a[largest] < 0:
                a = -a
            packed = largest
            kept = []
            for k in range(4):
                if k == largest:
                    continue
                u = int(min(max(round((a[k] * SQRT2 * 0.5 + 0.5) * 1023), 0),
                            1023))
                packed = (packed << 10) | u
                kept.append((u / 1023.0 - 0.5) * SQRT2)
            m = math.sqrt(max(0.0, 1.0 - sum(v * v for v in kept)))
            wxyz = kept[:largest] + [m] + kept[largest:]
            exp_q[i] = [wxyz[1], wxyz[2], wxyz[3], wxyz[0]]

            # Color and opacity bytes.
            rgb = []
            for axis in range(3):
                if color_bounds:
                    lo = float(bounds[12 + axis])
                    hi = float(bounds[15 + axis])
                    span = hi - lo
                    f = 0.0 if span == 0 else (color[i, axis] - lo) / span
                else:
                    lo, hi, f = 0.0, 1.0, color[i, axis]
                byte = int(min(max(round(f * 255), 0), 255))
                rgb.append(byte)
                exp_color[i, axis] = lerp(lo, hi, byte / 255.0)
            abyte = int(min(max(round(alpha[i] * 255), 0), 255))
            exp_alpha[i] = abyte / 255.0
            color_word = (rgb[0] << 24) | (rgb[1] << 16) | (rgb[2] << 8) | abyte
            vertex_rows += struct.pack("<IIII", words[0], packed, words[1],
                                       color_word)

    rest = REST[t["degree"]]
    sh_rows = bytearray()
    exp_sh = np.zeros((n, rest, 3))
    for i in range(n):
        # Channel-major: every red coefficient, then green, then blue.
        for channel in range(3):
            for k in range(rest):
                value = t["sh"][i, k, channel] / 8.0 + 0.5
                byte = int(max(0, min(255, math.trunc(value * 256))))
                sh_rows.append(byte)
                unit = 0.0 if byte == 0 else 1.0 if byte == 255 else (
                    (byte + 0.5) / 256.0)
                exp_sh[i, k, channel] = (unit - 0.5) * 8.0

    header = ["ply", "format binary_little_endian 1.0",
              "comment written by the flutter_scene fixture generator",
              f"element chunk {chunks}"]
    names = ["min_x", "min_y", "min_z", "max_x", "max_y", "max_z",
             "min_scale_x", "min_scale_y", "min_scale_z",
             "max_scale_x", "max_scale_y", "max_scale_z"]
    if color_bounds:
        names += ["min_r", "min_g", "min_b", "max_r", "max_g", "max_b"]
    header += [f"property float {p}" for p in names]
    header += [f"element vertex {n}", "property uint packed_position",
               "property uint packed_rotation", "property uint packed_scale",
               "property uint packed_color"]
    if rest:
        header += [f"element sh {n}"]
        header += [f"property uchar f_rest_{k}" for k in range(rest * 3)]
    header += ["end_header", ""]
    data = "\n".join(header).encode() + bytes(chunk_rows) + bytes(
        vertex_rows) + bytes(sh_rows)
    with open(name, "wb") as f:
        f.write(data)
    write_expected(name, exp_pos, exp_scale, normalized(exp_q), exp_color,
                   exp_alpha, exp_sh, t["degree"])


# ---------------------------------------------------------------- SOG


def webp(pixels):
    """Lossless WebP of an (h, w, 4) uint8 array, RGB kept under zero alpha."""
    out = io.BytesIO()
    Image.fromarray(pixels, "RGBA").save(out, "WEBP", lossless=True,
                                         exact=True, quality=100)
    return out.getvalue()


def write_sog(name, t, version, palette_from_splats=False):
    n = t["count"]
    width = math.ceil(math.sqrt(n) / 4) * 4
    height = math.ceil(n / width / 4) * 4
    cells = width * height

    def image():
        px = np.zeros((cells, 4), dtype=np.uint8)
        px[:, 3] = 255
        return px

    def finish(px):
        return webp(px.reshape(height, width, 4))

    # Means, sixteen bits in a log domain.
    logged = np.sign(t["positions"]) * np.log(np.abs(t["positions"]) + 1.0)
    mins = logged.min(axis=0)
    maxs = logged.max(axis=0)
    q = np.clip(np.round((logged - mins) / (maxs - mins) * 65535.0), 0,
                65535).astype(np.int64)
    low, high = image(), image()
    low[:n, :3] = q & 255
    high[:n, :3] = q >> 8
    value = mins * (1 - q / 65535.0) + maxs * (q / 65535.0)
    exp_pos = np.sign(value) * (np.exp(np.abs(value)) - 1.0)

    def codebook(values):
        book = np.linspace(values.min(), values.max(), 256)
        index = np.abs(values[..., None] - book).argmin(axis=-1)
        return book, index.astype(np.uint8)

    scale_book, scale_index = codebook(t["log_scales"])
    scales = image()
    scales[:n, :3] = scale_index
    exp_scale = np.exp(scale_book[scale_index])

    color_book, color_index = codebook(t["dc"])
    sh0 = image()
    sh0[:n, :3] = color_index
    alpha = sigmoid(t["logits"])
    if version == 2:
        abyte = np.clip(np.round(alpha * 255.0), 0, 255).astype(np.uint8)
        exp_alpha = abyte / 255.0
    else:
        abyte = np.clip(np.round(np.sqrt(alpha) * 204.0), 0,
                        255).astype(np.uint8)
        exp_alpha = np.minimum(1.0, (abyte / 204.0) ** 2)
    sh0[:n, 3] = abyte
    exp_color = 0.5 + SH_C0 * color_book[color_index]

    quats = image()
    exp_q = np.zeros((n, 4))
    for i in range(n):
        x, y, z, w = t["rotations"][i]
        if version == 2:
            a = np.array([w, x, y, z])
            largest = int(np.argmax(np.abs(a)))
            if a[largest] < 0:
                a = -a
            kept = [k for k in range(4) if k != largest]
            b = [int(min(max(round((a[k] * SQRT2 * 0.5 + 0.5) * 255), 0), 255))
                 for k in kept]
            quats[i] = b + [252 + largest]
            v = [(c / 255.0 - 0.5) * SQRT2 for c in b]
            d = math.sqrt(max(0.0, 1.0 - sum(c * c for c in v)))
            wxyz = v[:largest] + [d] + v[largest:]
            exp_q[i] = [wxyz[1], wxyz[2], wxyz[3], wxyz[0]]
        else:
            if w < 0:
                x, y, z, w = -x, -y, -z, -w
            theta = math.acos(min(1.0, w))
            norm = math.sqrt(x * x + y * y + z * z)
            r = theta / (math.pi / 2)
            p = [c / norm * r if norm > 0 else 0.0 for c in (x, y, z)]
            b = [int(min(max(round(c * 127 + 128), 0), 255)) for c in p]
            quats[i] = b + [255]
            px, py, pz = [(c - 128) / 127.0 for c in b]
            length = math.sqrt(px * px + py * py + pz * pz)
            half = math.pi / 2 * length
            k = math.sin(half) / length if length > 0 else 0.0
            exp_q[i] = [px * k, py * k, pz * k, math.cos(half)]

    meta = {
        "version": version,
        "count": n,
        "means": {"mins": list(mins), "maxs": list(maxs),
                  "files": ["means_l.webp", "means_u.webp"]},
        "scales": {"codebook": list(scale_book), "files": ["scales.webp"]},
        "quats": {"files": ["quats.webp"]},
        "sh0": {"codebook": list(color_book), "files": ["sh0.webp"]},
    }
    files = {
        "means_l.webp": finish(low),
        "means_u.webp": finish(high),
        "scales.webp": finish(scales),
        "quats.webp": finish(quats),
        "sh0.webp": finish(sh0),
    }

    rest = REST[t["degree"]]
    exp_sh = np.zeros((n, rest, 3))
    if rest:
        rng = np.random.default_rng(99)
        # More palette entries than one row holds, so the second row is read.
        palette = 70
        centroid_values = rng.uniform(-0.8, 0.8, size=(palette, rest, 3))
        if palette_from_splats:
            # The palette a real writer would cluster, here the harmonics of
            # the first splats, each splat labeled with the nearest.
            centroid_values = t["sh"][np.arange(palette) % n]
        sh_book = np.linspace(-1.0, 1.0, 256)
        centroid_index = np.abs(centroid_values[..., None] -
                                sh_book).argmin(axis=-1).astype(np.uint8)
        rows = math.ceil(palette / 64)
        centroids = np.zeros((rows, 64 * rest, 4), dtype=np.uint8)
        centroids[..., 3] = 255
        for entry in range(palette):
            row, column = divmod(entry, 64)
            centroids[row, column * rest:(column + 1) * rest, :3] = (
                centroid_index[entry])
        label_values = rng.integers(0, palette, size=n)
        if palette_from_splats:
            distance = ((t["sh"][:, None] - centroid_values[None]) ** 2).sum(
                axis=(2, 3))
            label_values = distance.argmin(axis=1)
        labels = image()
        labels[:n, 0] = label_values & 255
        labels[:n, 1] = (label_values >> 8) & 255
        if version == 3:
            labels[:n, 2] = (label_values >> 16) & 255
        exp_sh = sh_book[centroid_index[label_values]]
        meta["shN"] = {"count": palette, "bands": t["degree"],
                       "codebook": list(sh_book),
                       "files": ["shN_centroids.webp", "shN_labels.webp"]}
        files["shN_centroids.webp"] = webp(centroids)
        files["shN_labels.webp"] = finish(labels)

    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as archive:
        entries = [("meta.json", json.dumps(meta).encode())] + sorted(
            files.items())
        for entry, data in entries:
            info = zipfile.ZipInfo(entry, date_time=(2026, 1, 1, 0, 0, 0))
            archive.writestr(info, data)
    with open(name, "wb") as f:
        f.write(out.getvalue())
    write_expected(name, exp_pos, exp_scale, normalized(exp_q), exp_color,
                   exp_alpha, exp_sh, t["degree"])


# --------------------------------------------------------------- glTF


def glb(document, binary):
    text = json.dumps(document, separators=(",", ":")).encode()
    text += b" " * (-len(text) % 4)
    binary += b"\0" * (-len(binary) % 4)
    body = (struct.pack("<II", len(text), 0x4E4F534A) + text +
            struct.pack("<II", len(binary), 0x004E4942) + binary)
    return struct.pack("<4sII", b"glTF", 2, 12 + len(body)) + body


def write_gltf(name, t, color_space="lin_rec709_display"):
    n = t["count"]
    binary = bytearray()
    views = []
    accessors = []

    def add(array, component, kind, normalized_flag=False):
        while len(binary) % 4:
            binary.append(0)
        views.append({"buffer": 0, "byteOffset": len(binary),
                      "byteLength": len(array.tobytes())})
        binary.extend(array.tobytes())
        accessor = {"bufferView": len(views) - 1, "componentType": component,
                    "count": n, "type": kind}
        if normalized_flag:
            accessor["normalized"] = True
        accessors.append(accessor)
        return len(accessors) - 1

    positions = t["positions"].astype("<f4")
    scales = np.exp(t["log_scales"]).astype("<f4")
    # Rotations as normalized 16-bit and opacity as normalized 8-bit, the
    # quantized forms the extension allows.
    rotation_shorts = np.clip(np.round(t["rotations"] * 32767.0), -32767,
                              32767).astype("<i2")
    opacity_bytes = np.clip(np.round(sigmoid(t["logits"]) * 255.0), 0,
                            255).astype(np.uint8)
    dc = t["dc"].astype("<f4")
    attributes = {
        "POSITION": add(positions, 5126, "VEC3"),
        "KHR_gaussian_splatting:ROTATION": add(rotation_shorts, 5122, "VEC4",
                                               True),
        "KHR_gaussian_splatting:SCALE": add(scales, 5126, "VEC3"),
        "KHR_gaussian_splatting:OPACITY": add(opacity_bytes, 5121, "SCALAR",
                                              True),
        "KHR_gaussian_splatting:SH_DEGREE_0_COEF_0": add(dc, 5126, "VEC3"),
    }
    sh = t["sh"].astype("<f4")
    index = 0
    for level in range(1, t["degree"] + 1):
        for m in range(2 * level + 1):
            attributes[f"KHR_gaussian_splatting:SH_DEGREE_{level}_COEF_{m}"] = (
                add(np.ascontiguousarray(sh[:, index, :]), 5126, "VEC3"))
            index += 1
    accessors[0]["min"] = [float(v) for v in positions.min(axis=0)]
    accessors[0]["max"] = [float(v) for v in positions.max(axis=0)]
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
                "colorSpace": color_space,
            }},
        }]}],
        "accessors": accessors,
        "bufferViews": views,
        "buffers": [{"byteLength": len(binary)}],
    }
    document["buffers"][0]["byteLength"] = len(binary) + (-len(binary) % 4)
    with open(name, "wb") as f:
        f.write(glb(document, bytearray(binary)))
    q = np.maximum(rotation_shorts.astype(np.float64) / 32767.0, -1.0)
    write_expected(
        name,
        positions.astype(np.float64),
        scales.astype(np.float64),
        normalized(q),
        0.5 + SH_C0 * dc.astype(np.float64),
        opacity_bytes / 255.0,
        sh.astype(np.float64),
        t["degree"],
    )


def write_gltf_spz(name, spz_bytes, spz_expected):
    count = struct.unpack("<I", gzip.decompress(spz_bytes)[8:12])[0]
    binary = bytearray(spz_bytes)
    document = {
        "asset": {"version": "2.0"},
        "extensionsUsed": ["KHR_gaussian_splatting",
                           "KHR_gaussian_splatting_compression_spz_2"],
        "extensionsRequired": ["KHR_gaussian_splatting",
                               "KHR_gaussian_splatting_compression_spz_2"],
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0}],
        "meshes": [{"primitives": [{
            "mode": 0,
            "attributes": {"POSITION": 0},
            "extensions": {"KHR_gaussian_splatting": {
                "kernel": "ellipse",
                "colorSpace": "srgb_rec709_display",
                "extensions": {"KHR_gaussian_splatting_compression_spz_2": {
                    "bufferView": 0,
                }},
            }},
        }]}],
        "accessors": [{"componentType": 5126, "count": count, "type": "VEC3"}],
        "bufferViews": [{"buffer": 0, "byteOffset": 0,
                         "byteLength": len(spz_bytes)}],
        "buffers": [{"byteLength": len(binary) + (-len(binary) % 4)}],
    }
    with open(name, "wb") as f:
        f.write(glb(document, binary))
    with open(spz_expected, "rb") as src, open(name + ".expected", "wb") as dst:
        dst.write(src.read())


# ------------------------------------------------------------- driver

FIXTURES = [
    "splats_v2.spz", "splats_v3.spz", "splats_v4.spz", "splats_v4_plain.spz",
    "splats.compressed.ply", "splats_plain.compressed.ply",
    "splats_v2.sog", "splats_v3.sog",
    "splats.glb", "splats_spz.glb",
]


def main():
    write_spz("splats_v2.spz", truth(24, 1, 1), 2)
    v3 = write_spz("splats_v3.spz", truth(24, 3, 2), 3)
    write_spz("splats_v4.spz", truth(24, 2, 3), 4)
    # No spherical harmonics, so one stream fewer.
    write_spz("splats_v4_plain.spz", truth(12, 0, 4), 4)
    # More than one chunk of 256.
    write_compressed_ply("splats.compressed.ply", truth(300, 1, 5))
    write_compressed_ply("splats_plain.compressed.ply", truth(40, 0, 6),
                         color_bounds=False)
    write_sog("splats_v2.sog", truth(40, 1, 7), 2)
    write_sog("splats_v3.sog", truth(40, 3, 8), 3)
    write_gltf("splats.glb", truth(24, 2, 9))
    write_gltf_spz("splats_spz.glb", v3, "splats_v3.spz.expected")

    lines = [
        "// GENERATED by generate.py from the fixture files beside it. Do not",
        "// edit. Holds each fixture and what it decodes to as base64, for the",
        "// tests that run where there is no file system.",
        "",
        "// dart format off",
        "",
        "/// The splat fixtures by file name.",
        "const Map<String, String> kSplatFixtures = {",
    ]
    for name in FIXTURES:
        for path in (name, name + ".expected"):
            with open(path, "rb") as f:
                data = base64.b64encode(f.read()).decode()
            lines.append(f"  '{path}':")
            for start in range(0, len(data), 76):
                lines.append(f"      '{data[start:start + 76]}'")
            lines[-1] += ","
    lines += ["};", ""]
    with open("splat_fixtures.g.dart", "w") as f:
        f.write("\n".join(lines))


if __name__ == "__main__":
    main()

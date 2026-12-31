#!/usr/bin/env python3
"""Writes ../assets/splats/shell.*, the files the splat_formats scene loads.

One small splat set in each format the engine reads beyond the two it
started with, so the scene draws the same shell four times and a decoder
that goes wrong shows as the odd one out. The encoders are the ones the
decode tests' fixtures come from.

Needs numpy, Pillow with WebP support, and zstandard.
"""

import importlib.util
import math
import os

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURES = os.path.join(HERE, "..", "..", "..", "packages", "flutter_scene",
                        "test", "splats", "fixtures", "generate.py")
spec = importlib.util.spec_from_file_location("fixtures", FIXTURES)
fixtures = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixtures)


def shell(count=600, seed=20261231):
    """Anisotropic splats on a fuzzy shell, hue turning with height."""
    rng = np.random.default_rng(seed)
    theta = rng.uniform(0, 2 * math.pi, count)
    phi = np.arccos(rng.uniform(-1, 1, count))
    radius = rng.uniform(0.34, 0.6, count)
    positions = np.stack([radius * np.sin(phi) * np.cos(theta),
                          radius * np.cos(phi),
                          radius * np.sin(phi) * np.sin(theta)], axis=1)
    length = rng.uniform(0.035, 0.07, count)
    scales = np.stack([length * 2.4, length * 0.8, length], axis=1)
    yaw = rng.uniform(0, math.pi, count)
    rotations = np.stack([np.zeros(count), np.sin(yaw / 2), np.zeros(count),
                          np.cos(yaw / 2)], axis=1)
    h = (positions[:, 1] + 0.6) / 1.2
    color = np.stack([0.5 + 0.5 * np.cos(6.28318 * (h + k))
                      for k in (0.0, 0.33, 0.66)], axis=1)
    opacity = rng.uniform(0.6, 0.95, count)
    return {
        "count": count,
        "degree": 1,
        "positions": positions,
        "log_scales": np.log(scales),
        "rotations": rotations,
        "dc": (color - 0.5) / fixtures.SH_C0,
        "logits": np.log(opacity / (1 - opacity)),
        "sh": rng.uniform(-0.15, 0.15, (count, 3, 3)),
    }


def main():
    out = os.path.join(HERE, "..", "assets", "splats")
    os.makedirs(out, exist_ok=True)
    os.chdir(out)
    splats = shell()
    fixtures.write_spz("shell.spz", splats, 4)
    fixtures.write_compressed_ply("shell.compressed.ply", splats)
    fixtures.write_sog("shell.sog", splats, 3, palette_from_splats=True)
    fixtures.write_gltf("shell.glb", splats,
                        color_space="srgb_rec709_display")
    for name in os.listdir("."):
        if name.endswith(".expected"):
            os.remove(name)
        else:
            print(name, os.path.getsize(name))


if __name__ == "__main__":
    main()

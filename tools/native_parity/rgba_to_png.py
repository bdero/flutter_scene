"""Turns raw premultiplied RGBA8 frames into PNGs over magenta.

usage: rgba_to_png.py <directory of .rgba> <output directory> <width> <height>
"""
import sys, os
from PIL import Image
import numpy as np
src, dst, w, h = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
os.makedirs(dst, exist_ok=True)
for name in sorted(os.listdir(src)):
    if not name.endswith('.rgba'): continue
    a = np.frombuffer(open(os.path.join(src, name), 'rb').read(), dtype=np.uint8).reshape(h, w, 4).astype(np.float32)
    # Premultiplied color over magenta, as the smoke captures are shown.
    alpha = a[..., 3:4] / 255.0
    bg = np.array([255, 0, 255], dtype=np.float32)
    rgb = np.clip(a[..., :3] + bg * (1 - alpha), 0, 255).astype(np.uint8)
    Image.fromarray(rgb, 'RGB').save(os.path.join(dst, name[:-5] + '.png'))

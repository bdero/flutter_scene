"""Measure submission of individual draws on macOS release paths."""
import argparse
import hashlib
import json
import os
import plistlib
from pathlib import Path
from statistics import median
import subprocess
from tempfile import TemporaryDirectory

from compare import APPS, FLUTTER, METAL

SIZES = (100, 300, 1000, 3000, 10000, 30000, 100000)
# "native" is the existing Dart packet path. "metal" has no Dart runtime.
PATHS = ('flutter', 'dart', 'native', 'metal')
BATCHES = ('fixed', 'bulk', 'replay')


def launch_orders(paths=PATHS):
    # A balanced Latin square. For odd sizes reverse each row as well.
    # Each path occupies each position twice and follows every other path
    # twice within a round across the complete experiment.
    n = len(paths)
    steps = [0] + [(j + 1) // 2 if j % 2 else -j // 2 for j in range(1, n)]
    orders = [tuple(paths[(i + j) % n] for j in steps) for i in range(n)]
    if n % 2:
        return orders + [row[::-1] for row in orders]
    return orders + orders[::-1]


def build():
    subprocess.run(['flutter', 'build', 'macos', '--release', '-t',
                    'lib/draw_compare.dart'], cwd=FLUTTER, check=True)
    subprocess.run(['dart', 'pub', 'get'], cwd=METAL, check=True)
    subprocess.run(['dart', 'build', 'cli', '-t', 'bin/draw_compare.dart',
                    '-o', 'build/draws'], cwd=METAL, check=True)
    subprocess.run(['xcrun', 'clang++', '-std=c++17', '-fobjc-arc', '-dynamiclib',
                    '-O3', '-framework', 'Foundation', '-framework', 'Metal',
                    '../../packages/scene_metal/native/command_stream.mm',
                    '-o', 'build/command_stream.dylib'], cwd=METAL, check=True)
    subprocess.run(['xcrun', 'clang++', '-std=c++17', '-fobjc-arc', '-O3',
                    '-framework', 'Foundation', '-framework', 'Metal',
                    'native/draw_compare.mm', '-o', 'build/metal_draws'],
                   cwd=METAL, check=True)


def check_image(file, count):
    # The red mask must have exactly the first N cells filled, six samples
    # per right triangle. Compare *all* four channels across every launch.
    pixels = file.read_bytes()
    filled, extra = divmod(count, 400)

    def row(n):
        return b''.join((b'\xff' * i + bytes(4 - i)) * n + bytes(4 * (400 - n))
                        for i in (3, 2, 1, 0))

    mask = row(400) * filled
    if extra:
        mask += row(extra)
    if len(pixels) != 1600 * 1000 * 4 or pixels[::4] != mask.ljust(1600 * 1000, b'\0'):
        raise ValueError(f'Incorrect triangle grid for {file}')
    return hashlib.sha256(pixels).hexdigest()


def sample(name, command, folder, checks):
    prefix = folder / name
    output = subprocess.check_output(command, cwd=METAL, text=True,
                                     env={**os.environ, 'DRAW_CAPTURE': str(prefix)})
    rows = [json.loads(line.split('DRAWS ', 1)[1])
            for line in output.splitlines() if 'DRAWS ' in line]
    if tuple(r['draws'] for r in rows) != SIZES:
        raise ValueError(f'Incomplete {name} benchmark')
    for row in rows:
        count = row['draws']
        image = Path(f'{prefix}-{count}.rgba')
        digest = check_image(image, count)
        image.unlink()
        check = dict(sha256=digest, frames=row['frames'], warmup=row['warmup'])
        if (row['path'] != name or row['depth'] != 3 or row['elapsedUs'] <= 0
                or len(row['samples']) != row['frames']
                or checks.setdefault(count, check) != check):
            raise ValueError(f'Image or workload mismatch on {name} at {count}')
        if name in ('native', *BATCHES) and any(
                s['calls'] != 1 for s in row['samples']):
            raise ValueError('Expected one packet submission per pass')
    return rows


def report(runs, paths=PATHS):
    print('draws  path     drained ms    fps   cpu ms  loop ms  packet ms  gpu ms  setup ms')
    for i, count in enumerate(SIZES):
        for name in paths:
            rows = [r[i] for r in runs if r[i]['path'] == name]
            ms = median(r['elapsedUs'] / r['frames'] for r in rows) / 1000
            stats = []
            for key in ('cpuUs', 'loopUs', 'nativeUs', 'gpuUs'):
                if all(key in s for r in rows for s in r['samples']):
                    value = median(median(s[key] for s in r['samples']) for r in rows)
                    stats.append(f'{value/1000:8.3f}')
                else:
                    stats.append('       -')
            if name in ('native', *BATCHES) and all('setupUs' in r for r in rows):
                stats.append(f"{median(r['setupUs'] for r in rows)/1000:8.3f}")
            else:
                stats.append('       -')
            print(f'{count:6} {name:7} {ms:9.3f} {1000/ms:8.1f}', *stats)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--batches', action='store_true',
                        help='Include fixed-state, bulk generation and static replay')
    args = parser.parse_args()
    if not args.no_build:
        build()

    binary = METAL / 'build/draws/bundle/bin/draw_compare'
    paths = {'flutter': [FLUTTER / APPS['flutter_gpu'][1]],
             'dart': [binary, 'dart'], 'native': [binary, 'native'],
             'metal': [METAL / 'build/metal_draws']}
    if args.batches:
        for mode in BATCHES:
            paths[mode] = [binary, mode]
    # Readbacks stay inside the sandbox of the Flutter app.
    contents = paths['flutter'][0].parents[1]
    bundle_id = plistlib.loads((contents / 'Info.plist').read_bytes())['CFBundleIdentifier']
    scratch = Path.home() / 'Library/Containers' / bundle_id / 'Data/tmp'
    if not scratch.is_dir():
        subprocess.run(paths['flutter'], cwd=METAL, check=True,
                       env={k: v for k, v in os.environ.items() if k != 'DRAW_CAPTURE'})
    checks, runs = {}, []
    with TemporaryDirectory(dir=scratch, prefix='draws-') as tmp:
        for order in launch_orders(tuple(paths)):
            print(' '.join(order), flush=True)
            for name in order:
                runs.append(sample(name, paths[name], Path(tmp), checks))
    filename = 'draws-batches.json' if args.batches else 'draws-four.json'
    (METAL / 'build' / filename).write_text(
        json.dumps(dict(checks=checks, runs=runs), indent=2) + '\n')
    report(runs, paths)


if __name__ == '__main__':
    main()

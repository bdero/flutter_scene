"""Compare the same heterogeneous city across Flutter GPU and Metal on macOS."""
import argparse
import json
import os
import plistlib
from pathlib import Path
from statistics import median
import subprocess
from tempfile import TemporaryDirectory

from compare import APPS, FLUTTER, METAL


def build():
    subprocess.run(['flutter', 'build', 'macos', '--release', '-t',
                    'lib/skyline_compare.dart'], cwd=FLUTTER, check=True)
    subprocess.run(['dart', 'pub', 'get'], cwd=METAL, check=True)
    subprocess.run(['dart', 'build', 'cli', '-t', 'bin/skyline_compare.dart',
                    '-o', 'build/skyline'], cwd=METAL, check=True)


def sample(command, prefix):
    env = {**os.environ, 'SKYLINE_CAPTURE': str(prefix)}
    output = subprocess.check_output(command, cwd=METAL, env=env, text=True)
    for line in output.splitlines():
        if line.startswith('SKYLINE '):
            return json.loads(line.removeprefix('SKYLINE '))
    raise RuntimeError(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--no-build', action='store_true')
    args = parser.parse_args()
    if not args.no_build:
        build()

    binary = METAL / 'build/skyline/bundle/bin/skyline_compare'
    paths = {'flutter': [FLUTTER / APPS['flutter_gpu'][1]],
             **{name: [binary, name] for name in ('direct', 'loop', 'fixed', 'counted')}}
    order = list(paths)
    times = {key: [] for key in order}
    reference = None
    # The release app is sandboxed. Keep its three raw readbacks inside
    # its own temporary directory without changing the app entitlements.
    contents = paths['flutter'][0].parents[1]
    bundle_id = plistlib.loads((contents / 'Info.plist').read_bytes())['CFBundleIdentifier']
    scratch = Path.home() / 'Library/Containers' / bundle_id / 'Data/tmp'
    if not scratch.is_dir():
        # macOS provisions the container on first launch.
        subprocess.run(paths['flutter'], cwd=METAL, check=True,
                       env={k: v for k, v in os.environ.items() if k != 'SKYLINE_CAPTURE'})
    with TemporaryDirectory(dir=scratch, prefix='skyline-') as tmp:
        # Each path runs once at each position. Captures are outside the timer.
        for i in range(len(order)):
            for name in order[i:] + order[:i]:
                row = sample(paths[name], Path(tmp) / name)
                if reference is None:
                    reference = row['checks']
                    print(reference, flush=True)
                if (row['frames'] != 180 or row['checks'] != reference
                        or row['path'] != ('direct' if name == 'flutter' else name)):
                    raise ValueError(f'Unexpected workload for {name}: {row}')
                for check in reference:
                    frame = check['frame']
                    rgba = (Path(tmp) / f'{name}-{frame}.rgba').read_bytes()
                    baseline = (Path(tmp) / f'flutter-{frame}.rgba').read_bytes()
                    if len(rgba) != 960 * 540 * 4 or rgba == rgba[:4] * (960 * 540):
                        raise ValueError(f'Empty frame {frame} on {name}')
                    if rgba != baseline:
                        raise ValueError(f'Image mismatch at frame {frame} on {name}')
                times[name].append(row['us'])
                print(name, row['us'], flush=True)
    result = {'frames': 180, 'checks': reference, 'elapsedUs': times}
    (METAL / 'build/skyline.json').write_text(json.dumps(result, indent=2) + '\n')
    for name, runs in times.items():
        ms = median(runs) / 180000
        print(f'{name:10} {ms:.3f} ms/frame, {1000/ms:.1f} fps')


if __name__ == '__main__':
    main()

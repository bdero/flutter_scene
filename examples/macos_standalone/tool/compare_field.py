"""Measure the same linear culling workload with three release paths on macOS."""
import argparse
from itertools import permutations
import json
import os
import re
from statistics import median
import subprocess

from compare import APPS, FLUTTER, METAL


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--city', action='store_true',
                        help='Run the 16-second uncapped city flight on each path')
    args = parser.parse_args()
    if not args.no_build:
        subprocess.run(['flutter', 'build', 'macos', '--release', '-t', 'lib/field_compare.dart'],
                       cwd=FLUTTER, check=True)
        subprocess.run(['dart', 'pub', 'get'], cwd=METAL, check=True)
        subprocess.run(['dart', 'build', 'cli', '-t', 'bin/field_compare.dart', '-o', 'build/field'],
                       cwd=METAL, check=True)

    direct = METAL / 'build/field/bundle/bin/field_compare'
    paths = {
        'Flutter GPU / Dart': [FLUTTER / APPS['flutter_gpu'][1]],
        'Direct Metal / Dart': [direct, '--cpu'],
        'Direct Metal / compute': [direct],
    }
    if args.city:
        for label, command in paths.items():
            print(label, flush=True)
            subprocess.run(command, cwd=METAL, check=True,
                           env={**os.environ, 'SCENE_CITY': '1'})
        return

    # Each path runs twice in each position.
    times = {key: [] for key in paths}
    for order in permutations(paths):
        for label in order:
            log = subprocess.check_output(paths[label], cwd=METAL, text=True)
            match = re.search(r'FIELD (\d+) candidates, (\d+) frames, (\d+) us', log)
            if not match:
                raise RuntimeError(log)
            candidates, samples, elapsed = map(int, match.groups())
            if (candidates, samples) != (4000000, 120):
                raise ValueError(f'Unexpected workload: {log}')
            times[label].append(elapsed)
            print(label, match[0], flush=True)

    (METAL / 'build/field_times_us.json').write_text(json.dumps(times, indent=2) + '\n')
    for label, runs in times.items():
        seconds = median(runs) / 1e6
        print(f'{label}: {seconds*1000:.1f} ms per batch, {samples/seconds:.1f} frames/s')


if __name__ == '__main__':
    main()

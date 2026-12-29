"""Measure the incremental cost of each InstancedMesh visibility stage on Metal."""
import argparse
import json
from statistics import median
import subprocess

from compare import METAL

# Each stage runs once in each position and follows every other stage once.
MODES = ('packed', 'ids', 'lod', 'hiz', 'lodFirst', 'temporal')
ORDER = (0, 1, 5, 2, 4, 3)
DRAWS = dict(zip(MODES, (1, 1, 3, 4, 3, 6)))


def run(mode):
    binary = METAL / 'build/visibility/bundle/bin/benchmark'
    output = subprocess.check_output(
        [binary, '--city-gpu', f'--visibility={mode}'], cwd=METAL, text=True, timeout=120)
    row, = (json.loads(line.split(' ', 1)[1]) for line in output.splitlines()
            if line.startswith('OFFSCREEN_JSON '))
    if (row['scenario'] != 'city_gpu' or row['visibility'] != mode or
            row['indirectDraws'] != DRAWS[mode] * row['samples'] or 'gpuUs' not in row):
        raise ValueError(f'Unexpected visibility workload: {row}')
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--no-build', action='store_true', help='Use an existing AOT build')
    if not parser.parse_args().no_build:
        subprocess.run(['dart', 'build', 'cli', '-t', 'bin/benchmark.dart',
                        '-o', 'build/visibility'], cwd=METAL, check=True)
    rows = []
    for trial in range(len(MODES)):
        for index in ORDER:
            mode = MODES[(index + trial) % len(MODES)]
            row = run(mode)
            if rows and any(rows[0][key] != row[key] for key in
                            ('width', 'height', 'samples', 'warmup', 'lots', 'depth')):
                raise ValueError('Workloads differed between runs')
            rows.append(dict(row, trial=trial + 1))
            print(f"{trial + 1}  {mode}  {row['wallUs']} us", flush=True)

    output = METAL / 'build/visibility.json'
    output.write_text(json.dumps(rows, indent=2) + '\n')
    print(f'Raw timings saved to {output}')
    print('| Visibility | FPS | CPU p50 | GPU sum p50 | GPU sum p95 | Completion p50 |')
    print('| --- | ---: | ---: | ---: | ---: | ---: |')
    for mode in MODES:
        runs = [r for r in rows if r['visibility'] == mode]
        fps = median(r['samples'] * 1e6 / r['wallUs'] for r in runs)

        def ms(key, percentile='p50'):
            return f'{median(r[key][percentile] for r in runs) / 1000:.3f} ms'

        print(f"| {mode} | {fps:.1f} | {ms('cpuUs')} | {ms('gpuUs')} | "
              f"{ms('gpuUs', 'p95')} | {ms('latencyUs')} |")


if __name__ == '__main__':
    main()

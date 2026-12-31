"""Build both macOS release executables, alternate runs and print Markdown."""
import argparse
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import sys
import time

METAL = Path(__file__).resolve().parents[1]
FLUTTER = METAL.parent / 'stress_bench'
APPS = {
    'flutter_gpu': (FLUTTER, 'build/macos/Build/Products/Release/stress_bench.app/Contents/MacOS/stress_bench'),
    'metal': (METAL, 'build/bench/bundle/bin/benchmark'),
}
WORK = ('scenario', 'width', 'height', 'warmup', 'samples', 'depth', 'draws', 'vertices')


def build():
    subprocess.run(['flutter', 'build', 'macos', '--release', '-t', 'lib/metal_compare.dart'],
                   cwd=FLUTTER, check=True, stdout=sys.stderr)
    subprocess.run(['dart', 'pub', 'get'], cwd=METAL, check=True, stdout=sys.stderr)
    subprocess.run(['dart', 'build', 'cli', '-t', 'bin/benchmark.dart', '-o', 'build/bench'],
                   cwd=METAL, check=True, stdout=sys.stderr)


def run(backend, args=(), env=None, *, expected_rows=6):
    folder, binary = APPS[backend]
    rows = []
    first_ms = None
    start = time.monotonic()
    with subprocess.Popen([folder / binary, *args], cwd=folder, stdout=subprocess.PIPE,
                          env=None if env is None else {**os.environ, **env},
                          text=True) as process:
        for line in process.stdout:
            if line.startswith('OFFSCREEN_READY'):
                first_ms = (time.monotonic() - start) * 1000
            elif line.startswith('OFFSCREEN_JSON '):
                row = json.loads(line.split(' ', 1)[1])
                if row['backend'] != backend or (backend == 'metal' and 'gpuUs' not in row):
                    raise ValueError(f'Unexpected benchmark data: {row}')
                rows.append(row)
            else:
                print(line.rstrip(), file=sys.stderr)
        if process.wait() or first_ms is None or len(rows) != expected_rows:
            raise RuntimeError(f'Incomplete {backend} run')
    return dict(backend=backend, first_ms=first_ms, rows=rows)


def validate(runs):
    reference = runs[0]['rows']
    for trial in runs:
        for a, b in zip(reference, trial['rows']):
            for key in WORK:
                if a[key] != b[key]:
                    raise ValueError(f"{a['scenario']} differs in {key}: {a[key]} vs {b[key]}")


def report(runs):
    validate(runs)
    reference = runs[0]['rows']
    print('| Scene | Backend | Frames/s | CPU p50 | Frame p50 | Frame p95 | Frame p99 | GPU sum p50 |')
    print('|---|---|---:|---:|---:|---:|---:|---:|')
    for i, scene in enumerate(reference):
        for backend in APPS:
            rows = [r['rows'][i] for r in runs if r['backend'] == backend]

            def ms(key, percentile='p50'):
                return f'{median(r[key][percentile] for r in rows) / 1000:.2f}'

            fps = median(r['samples'] * 1e6 / r['wallUs'] for r in rows)
            gpu = ms('gpuUs') if backend == 'metal' else '—'
            print(f"| {scene['scenario']} | {backend} | {fps:.1f} | {ms('cpuUs')} | "
                  f"{ms('latencyUs')} | {ms('latencyUs', 'p95')} | {ms('latencyUs', 'p99')} | {gpu} |")
    print()
    for backend in APPS:
        trials = [r for r in runs if r['backend'] == backend]
        start = median(r['first_ms'] for r in trials)
        rss = median(r['rows'][-1]['peakRss'] for r in trials) / 2**20
        print(f"- {backend} reached the first completed frame in {start:.0f} ms "
              f"and peaked at {rss:.0f} MiB RSS.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--runs', type=int, default=4, help='Runs per backend')
    args = parser.parse_args()
    if args.runs < 1:
        parser.error('Need at least one run per backend')
    if not args.no_build:
        build()
    results = []
    output = METAL / 'build/comparison.json'
    for i in range(args.runs):
        for backend in (APPS if i % 2 == 0 else reversed(APPS)):
            print(f'Run {i + 1}/{args.runs} {backend}', file=sys.stderr)
            results.append(run(backend))
            output.write_text(json.dumps(results, indent=2) + '\n')
    report(results)


if __name__ == '__main__':
    main()

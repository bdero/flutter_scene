"""Compare the same Scene InstancedMesh flight on Flutter GPU and Metal."""
import argparse
from itertools import permutations
import json
import os
from statistics import median
import subprocess

from compare import APPS, METAL, build


PATHS = {
    'Flutter GPU / Dart': ('flutter_gpu', 'city_cpu'),
    'Direct Metal / Dart': ('metal', 'city_cpu'),
    'Direct Metal / compute': ('metal', 'city_gpu'),
}


def run(label):
    backend, scenario = PATHS[label]
    folder, binary = APPS[backend]
    command = [folder / binary]
    env = os.environ.copy()
    if backend == 'flutter_gpu':
        env['SCENE_INSTANCED_CITY'] = '1'
    else:
        command.append('--city-cpu' if scenario == 'city_cpu' else '--city-gpu')
    output = subprocess.check_output(command, cwd=folder, env=env, text=True, timeout=120)
    rows = [json.loads(line.split(' ', 1)[1]) for line in output.splitlines()
            if line.startswith('OFFSCREEN_JSON ')]
    if len(rows) != 1:
        raise RuntimeError(f'Expected one city result for {label}: {output}')
    row = rows[0]
    if (row['backend'], row['scenario']) != (backend, scenario):
        raise ValueError(f'Wrong workload for {label}: {row}')
    if backend == 'metal' and 'gpuUs' not in row:
        raise ValueError(f'Missing Metal timestamps for {label}')
    return row


def validate(rows):
    reference = next(row for row in rows if row['backend'] == 'flutter_gpu')
    for row in rows:
        for key in ('width', 'height', 'depth', 'warmup', 'samples', 'lots', 'draws'):
            if row[key] != reference[key]:
                raise ValueError(f"Different {key} for {row['backend']} / {row['scenario']}")
        if row['scenario'] == 'city_gpu':
            if row['indirectDraws'] != row['samples']:
                raise ValueError('Expected one indirect city draw per frame')
            continue
        if row['indirectDraws'] or len(row['directInstances']) != row['samples']:
            raise ValueError('Expected direct draws for every camera position')
        if row['directInstances'] != reference['directInstances']:
            raise ValueError('Per-frame direct instance counts differ across runs')
        if row['vertices'] != reference['vertices']:
            raise ValueError('Direct vertex/index counts differ across runs')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--no-build', action='store_true', help='Reuse the release binaries')
    if not parser.parse_args().no_build:
        build()

    # Each path runs twice in each position, in a fresh process every time.
    rows = []
    for trial, order in enumerate(permutations(PATHS), 1):
        for label in order:
            row = run(label)
            rows.append(dict(row, trial=trial))
            print(f"{trial}  {label}  {row['wallUs']} us", flush=True)

    validate(rows)
    output = METAL / 'build/instanced_city.json'
    output.write_text(json.dumps(rows, indent=2) + '\n')
    print(f'Raw runs saved to {output}')
    print('| Backend / culling | FPS | CPU p50 | CPU p95 | GPU sum p50 | Completion p50 |')
    print('| --- | ---: | ---: | ---: | ---: | ---: |')
    for label, (backend, scenario) in PATHS.items():
        runs = [r for r in rows if r['backend'] == backend and r['scenario'] == scenario]
        fps = median(r['samples'] * 1e6 / r['wallUs'] for r in runs)

        def ms(key, percentile='p50'):
            return f'{median(r[key][percentile] for r in runs) / 1000:.3f} ms'

        gpu = ms('gpuUs') if backend == 'metal' else '—'
        print(f"| {label} | {fps:.1f} | {ms('cpuUs')} | {ms('cpuUs', 'p95')} | "
              f"{gpu} | {ms('latencyUs')} |")


if __name__ == '__main__':
    main()

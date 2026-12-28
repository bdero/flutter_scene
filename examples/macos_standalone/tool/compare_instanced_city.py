"""Measure both InstancedMesh culling paths on the same Metal backend."""
import json
from statistics import median
import subprocess

from compare import METAL


def main():
    subprocess.run(['dart', 'build', 'cli', '-t', 'bin/benchmark.dart',
                    '-o', 'build/instanced_city'], cwd=METAL, check=True)
    binary = METAL / 'build/instanced_city/bundle/bin/benchmark'
    runs = {'city_cpu': [], 'city_gpu': []}
    for i in range(6):
        result = subprocess.run([binary, '--city', *(['--gpu-first'] if i % 2 else [])],
                                cwd=METAL, check=True, capture_output=True, text=True)
        print(result.stdout, end='')
        for line in result.stdout.splitlines():
            if line.startswith('OFFSCREEN_JSON '):
                row = json.loads(line.split(' ', 1)[1])
                runs[row['scenario']].append(row)

    print('| Culling | FPS | CPU p50 | CPU p95 | GPU p50 | Completion p50 |')
    print('| --- | ---: | ---: | ---: | ---: | ---: |')
    for scenario, rows in runs.items():
        if len(rows) != 6:
            raise RuntimeError(f'Incomplete results for {scenario}')
        fps = median(row['samples'] * 1e6 / row['wallUs'] for row in rows)
        times = [median(row[key][p] for row in rows) / 1000
                 for key, p in [('cpuUs', 'p50'), ('cpuUs', 'p95'),
                                ('gpuUs', 'p50'), ('latencyUs', 'p50')]]
        print(f'| {scenario} | {fps:.1f} | ' +
              ' | '.join(f'{ms:.3f} ms' for ms in times) + ' |')


if __name__ == '__main__':
    main()

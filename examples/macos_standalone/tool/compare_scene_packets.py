"""Measure native command recording on full Scene frames and tiled terrain."""
import argparse
import json
from pathlib import Path
import plistlib
from statistics import median
import subprocess
from tempfile import TemporaryDirectory

import compare
from compare_draws import launch_orders
from compare_optimizations import check_images

GENERAL = ('metal', 'packets', 'flutter')
TERRAIN = GENERAL + ('fixed', 'bulk', 'replay', 'merged')


def measure(mode, terrain, directory, reference):
    flutter = mode == 'flutter'
    env = {'SCENE_BENCH_CAPTURE': str(directory), 'SCENE_INSTANCED_CITY': '0',
           'SCENE_TERRAIN': '1' if terrain else '0'}
    flags = ['--terrain'] if terrain else []
    if mode == 'packets':
        flags.append('--packets')
    if mode not in GENERAL:
        flags.append(f'--tiles={mode}')
    run = compare.run('flutter_gpu' if flutter else 'metal', [] if flutter else flags,
                      env, expected_rows=1 if terrain else 6)
    validate_coverage(run['rows'], mode, terrain)
    run['captures'] = check_images(directory, run['rows'], reference)
    return dict(mode=mode, **run)


def validate_coverage(rows, mode, terrain):
    """Check that the requested fast path actually executed."""
    for row in rows:
        draws = 3 if mode == 'merged' else 32769
        if terrain and row['draws'] != draws * row['samples']:
            raise ValueError(f'Unexpected tile count on {mode}')
        if mode == 'flutter':
            continue

        metrics = row['metrics']
        draws = metrics['directDraws']['p50'] + metrics['indexedDraws']['p50']
        packets = draws if mode == 'packets' else 0
        batched = 32768 if mode in ('fixed', 'bulk', 'replay') else 0
        if (row['draws'] != draws * row['samples']
                or metrics['packetDraws']['p50'] != packets
                or metrics['batchDraws']['p50'] != batched):
            raise ValueError(f"Incorrect draw coverage on {mode} / {row['scenario']}")


def show(runs):
    for terrain, modes in [(False, GENERAL), (True, TERRAIN)]:
        group = [r for r in runs if r['terrain'] == terrain]
        if not group:
            continue
        for run in group:
            validate_coverage(run['rows'], run['mode'], terrain)
        print('scenario mode fps cpu_ms gpu_ms passes_ms direct indexed max_direct packet_calls')
        for index, scene in enumerate(group[0]['rows']):
            for mode in modes:
                rows = [r['rows'][index] for r in group if r['mode'] == mode]
                if not rows:
                    continue
                fps = median(r['samples'] * 1e6 / r['wallUs'] for r in rows)
                cpu = median(r['cpuUs']['p50'] for r in rows) / 1000
                gpu = '-'
                if mode != 'flutter':
                    gpu = f"{median(r['gpuUs']['p50'] for r in rows)/1000:.3f}"
                passes = median(r['metrics']['passesUs']['p50'] for r in rows) / 1000
                print(scene['scenario'], mode, f'{fps:.1f} {cpu:.3f} {gpu} {passes:.3f}',
                      *(median(r['metrics'][key]['p50'] for r in rows) for key in
                        ('directDraws', 'indexedDraws', 'maxDirectPerPass', 'packetCalls')
                        if key in rows[0]['metrics']))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    if args.report:
        show(json.loads(args.report.read_text()))
        return
    if not args.no_build:
        compare.build()
        subprocess.run(['xcrun', 'clang++', '-std=c++17', '-fobjc-arc', '-dynamiclib',
                        '-O3', '-framework', 'Foundation', '-framework', 'Metal',
                        '../../packages/scene_metal/native/command_stream.mm',
                        '-o', 'build/command_stream.dylib'], cwd=compare.METAL, check=True)

    # All renderers write into the Flutter application's sandbox, after timing.
    contents = (compare.FLUTTER / compare.APPS['flutter_gpu'][1]).parents[1]
    bundle = plistlib.loads((contents / 'Info.plist').read_bytes())['CFBundleIdentifier']
    scratch = Path.home() / 'Library/Containers' / bundle / 'Data/tmp'
    if not scratch.is_dir():
        compare.run('flutter_gpu')
    output = compare.METAL / 'build/scene-packets.json'
    runs, reference = [], {}
    for terrain, modes in [(False, GENERAL), (True, TERRAIN)]:
        # All six orders of the three general controls. One Latin square for
        # terrain, so all seven modes occupy every launch position once.
        orders = launch_orders(modes)
        if terrain:
            orders = orders[:len(modes)]
        baseline = None
        for trial, order in enumerate(orders, start=1):
            for mode in order:
                print('terrain' if terrain else 'general', trial, mode, flush=True)
                with TemporaryDirectory(dir=scratch, prefix='packets-') as tmp:
                    run = measure(mode, terrain, Path(tmp), reference)
                if baseline is None:
                    baseline = run['rows']
                for a, b in zip(baseline, run['rows']):
                    for key in compare.WORK:
                        if key == 'draws' and mode == 'merged':
                            continue
                        if a[key] != b[key]:
                            raise ValueError(f"Mismatch in {key} for {mode} / {b['scenario']}")
                runs.append(dict(terrain=terrain, round=trial, **run))
                output.write_text(json.dumps(runs, indent=2) + '\n')
    show(runs)


if __name__ == '__main__':
    main()

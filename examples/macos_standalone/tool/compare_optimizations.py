"""Measure each Metal optimization independently against the same AOT binary."""
import argparse
import json
from pathlib import Path
from statistics import median
import tempfile

import compare

# A Williams design: every path occupies each launch position and follows
# every other path once over eight rounds. Use opposite rows for short runs.
MODES = ('none', 'qos', 'memoryless', 'fences', 'mapped', 'bindings', 'all', 'flutter')
ORDER = (0, 1, 7, 2, 6, 3, 5, 4)
SHIFTS = (0, 4, 2, 6, 1, 5, 3, 7)


def schedule(round_number):
    return [MODES[(i + SHIFTS[round_number % 8]) % 8] for i in ORDER]


def rates(runs, index, mode):
    result = {}
    for run in runs:
        if run['mode'] == mode:
            row = run['rows'][index]
            result[run['round']] = row['samples'] * 1e6 / row['wallUs']
    return result


def paired_change(control, candidate):
    if not control or control.keys() != candidate.keys():
        raise ValueError('Compare complete rounds only')
    ratios = [candidate[i] / control[i] for i in control]
    return (median(ratios) - 1) * 100, sum(x > 1 for x in ratios)


def show(runs):
    compare.validate(runs)
    scenes = runs[0]['rows']
    print('| Scene | ' + ' | '.join(MODES) + ' |')
    print('|---|' + '---:|' * len(MODES))
    for i, scene in enumerate(scenes):
        fps = [median(rates(runs, i, mode).values()) for mode in MODES]
        print('| ' + scene['scenario'] + ' | ' +
              ' | '.join(f'{value:.1f}' for value in fps) + ' |')
    print('Median FPS change within rounds vs none (wins)')
    print('| Scene | ' + ' | '.join(MODES[1:-1]) + ' |')
    print('|---|' + '---:|' * (len(MODES) - 2))
    for i, scene in enumerate(scenes):
        control = rates(runs, i, 'none')
        changes = [paired_change(control, rates(runs, i, mode)) for mode in MODES[1:-1]]
        print('| ' + scene['scenario'] + ' | ' +
              ' | '.join(f'{delta:+.1f}% ({wins}/{len(control)})'
                         for delta, wins in changes) + ' |')
    print('Median of frame p50s (none -> all)')
    for i, scene in enumerate(scenes):
        def metric(mode, name):
            return median(r['rows'][i]['metrics'][name]['p50'] for r in runs
                          if r['mode'] == mode)
        print(scene['scenario'], ' '.join(
            f"{k}={metric('none', k):g}->{metric('all', k):g}"
            for k in ('animateUs', 'updateUs', 'traversalUs', 'passesUs', 'renderUs',
                      'uploadUs', 'encoderOpenUs', 'submitUs', 'waitUs', 'commits',
                      'memorylessAttachments', 'foldedFences', 'uploadBytes',
                      'mappingReuses', 'skippedBindings', 'offsetOnlyBindings')))


def check_images(folder, rows, reference):
    # The runner reads the last completed frame only after stopping its clock.
    checks = {}
    for row in rows:
        key = row['scenario']
        rgba = (folder / f'{key}.rgba').read_bytes()
        count = row['width'] * row['height']
        if len(rgba) != 4 * count or rgba == rgba[:4] * count:
            raise ValueError(f'Empty capture for {key}')
        baseline = reference.setdefault(key, rgba)
        changed = error = peak = 0
        if rgba != baseline:
            # Across 15 control launches the orrery varied by up to 66
            # pixels, 279 total byte levels and 29 in a single channel.
            # All other scenes must match exactly.
            for x, y in zip(memoryview(rgba).cast('I'), memoryview(baseline).cast('I')):
                if x != y:
                    changed += 1
                    for shift in (0, 8, 16, 24):
                        delta = abs(((x >> shift) & 255) - ((y >> shift) & 255))
                        error += delta
                        peak = max(peak, delta)
            if (key != 'orrery' or changed * 5000 > count or
                    error * 4000 > len(rgba) or peak > 32):
                raise ValueError(f'{key}: {changed}/{count} pixels differ, '
                                 f'total absolute channel error {error}, peak {peak}')
        checks[key] = dict(changedPixels=changed, absoluteError=error, peakError=peak)
    return checks


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--report', type=Path, help='Summarize an existing JSON run')
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--rounds', type=int, default=8)
    parser.add_argument('--resume', action='store_true',
                        help='Continue an interrupted run with the same binaries')
    args = parser.parse_args()
    if args.report:
        runs = json.loads(args.report.read_text())
        if not runs or len(runs) % len(MODES):
            parser.error('Report requires complete rounds')
        show(runs)
        return
    if args.rounds < 1:
        parser.error('Need at least one round')
    if args.resume and not args.no_build:
        parser.error('--resume requires --no-build')
    if not args.no_build:
        compare.build()
    output = compare.METAL / 'build/optimizations.json'
    runs = json.loads(output.read_text()) if args.resume else []
    # Repeat an incomplete round, including its image comparisons.
    runs = runs[:len(runs) // len(MODES) * len(MODES)]
    reference = {}
    for trial in range(len(runs) // len(MODES), args.rounds):
        for mode in schedule(trial):
            print(f'Round {trial + 1}/{args.rounds} {mode}', flush=True)
            if mode == 'flutter':
                result = compare.run('flutter_gpu')
            else:
                flags = [f'--optimizations={mode}']
                if trial == 0:
                    with tempfile.TemporaryDirectory() as folder:
                        result = compare.run('metal', flags, {'SCENE_BENCH_CAPTURE': folder})
                        result['captures'] = check_images(Path(folder), result['rows'], reference)
                else:
                    result = compare.run('metal', flags)
            runs.append(dict(mode=mode, round=trial + 1, **result))
            compare.validate(runs)
            output.write_text(json.dumps(runs, indent=2) + '\n')
        show(runs)


if __name__ == '__main__':
    main()

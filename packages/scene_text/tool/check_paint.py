"""Enumerates color font faces and compares the complete paint matrix."""
import difflib
import itertools
import json
import os
from pathlib import Path
import struct
import subprocess
import sys

from fontTools.ttLib import TTFont


def faces(path):
    try:
        with path.open('rb') as stream:
            header = stream.read(12)
        if header[:4] == b'ttcf' and len(header) == 12:
            return min(struct.unpack('>I', header[8:12])[0], path.stat().st_size // 4)
        return 1
    except OSError:
        return 0


def metadata(path, face, helper):
    try:
        font = TTFont(path, fontNumber=face, lazy=True, ignoreDecompileErrors=True)
    except Exception:
        return None
    with font:
        tags = set(font.keys())
        if 'SVG ' in tags or not tags.intersection({'COLR', 'CPAL', 'sbix', 'CBDT', 'CBLC'}):
            return None
        process = subprocess.run([str(helper), str(path), '--face', str(face)], capture_output=True, check=True)
        info = json.loads(process.stdout)
        palettes = max(1, info['palettes'])
        locations = ['']
        axes = info['axes']
        for axis in axes:
            tag = bytes.fromhex(axis['tag']).decode('latin1')
            locations.extend(f'{tag}={value:.9g}' for value in (axis['min'], axis['max']))
        locations.extend(','.join(f"{bytes.fromhex(axis['tag']).decode('latin1')}={value:.9g}"
                                  for axis, value in zip(axes, instance)) for instance in info['instances'])
        return palettes, locations, [0, 16, 20, 64, 109, 160] if tags.intersection({'sbix', 'CBDT', 'CBLC'}) else [0]


def count_oracle(command):
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    lines = glyphs = 0
    prefix = b''
    tail = b''
    first = True
    while chunk := process.stdout.read(262144):
        lines += chunk.count(b'\n')
        glyphs += (tail + chunk).count(b'\nglyph ')
        if first:
            glyphs += chunk.startswith(b'glyph ')
            first = False
        if len(prefix) < 16000:
            prefix += chunk[:16000 - len(prefix)]
        tail = chunk[-6:]
    error = process.stderr.read()
    process.wait()
    return subprocess.CompletedProcess(command, process.returncode, prefix, error), lines, glyphs


def main():
    work = Path(sys.argv[1]).resolve()
    root = Path(os.environ.get('PAINT_REFERENCE', '/Users/bdero/projects/flutter_scene_root/reference/harfbuzz-14.6.0/test'))
    paths = sorted(p for p in root.rglob('*') if p.is_file())
    paths += [Path('/System/Library/Fonts/Apple Color Emoji.ttc')]
    if len(sys.argv) > 2:
        paths = [Path(p) for p in sys.argv[2:]]
    summary = dict(fonts=0, faces=0, runs=0, glyphs=0, differingLines=0, differingRuns=0, errors=0)
    results = []
    saved_diffs = set()
    for path in paths:
        counted = False
        for face in range(faces(path)):
            data = metadata(path, face, work / 'paint_metadata')
            if data is None:
                continue
            if not counted:
                summary['fonts'] += 1
                counted = True
            summary['faces'] += 1
            palettes, locations, ppems = data
            for palette, location, ppem in itertools.product(range(palettes), locations, ppems):
                options = ['--face', str(face), '--palette', str(palette), '--ppem', str(ppem),
                           '--foreground', '12345680']
                if location:
                    options += ['--variations', location.split('\0', 1)[0]]
                commands = [[str(work / exe), str(path), *options] for exe in ('paint_oracle', 'dump_paint')]
                dart = subprocess.run(commands[1], capture_output=True)
                streamed = dart.returncode != 0 and not dart.stdout
                if streamed:
                    oracle, oracle_lines, oracle_glyphs = count_oracle(commands[0])
                else:
                    oracle = subprocess.run(commands[0], capture_output=True)
                    oracle_glyphs = oracle.stdout.count(b'\nglyph ') + int(oracle.stdout.startswith(b'glyph '))
                summary['runs'] += 1
                summary['glyphs'] += oracle_glyphs
                record = dict(font=str(path), face=face, palette=palette, ppem=ppem, variations=location)
                if oracle.returncode or dart.returncode:
                    summary['errors'] += 1
                    record.update(oracleExit=oracle.returncode, dartExit=dart.returncode,
                                  error=(oracle.stderr + dart.stderr).decode('utf8', 'replace'))
                if oracle.stdout != dart.stdout:
                    summary['differingRuns'] += 1
                    count = 0
                    excerpt = []
                    if not dart.stdout or not oracle.stdout:
                        content = oracle.stdout or dart.stdout
                        count = oracle_lines if streamed else content.count(b'\n')
                        excerpt = [content[:16000].decode('utf8', 'replace')]
                    else:
                        diff = difflib.unified_diff(oracle.stdout.decode().splitlines(True),
                                                   dart.stdout.decode().splitlines(True),
                                                   fromfile='oracle', tofile='dart')
                        for line in diff:
                            count += line.startswith(('+', '-')) and not line.startswith(('+++', '---'))
                            if len(excerpt) < 200:
                                excerpt.append(line)
                    summary['differingLines'] += count
                    record['differingLines'] = count
                    key = (str(path), face)
                    if key not in saved_diffs:
                        (work / f"{summary['runs']:05d}.diff").write_text(''.join(excerpt))
                        saved_diffs.add(key)
                if 'error' in record or 'differingLines' in record:
                    results.append(record)
                    print(json.dumps(record), flush=True)
        if counted:
            print(json.dumps(dict(completed=str(path), runs=summary['runs'])), flush=True)
    (work / 'results.json').write_text(json.dumps(dict(summary=summary, failures=results), indent=2) + '\n')
    print(json.dumps(summary, sort_keys=True), flush=True)
    return int(summary['errors'] != 0 or summary['differingLines'] != 0)


if __name__ == '__main__':
    sys.exit(main())

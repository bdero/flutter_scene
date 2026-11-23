#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
layout_work="${LAYOUT_LOG_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/scene-text-layout.XXXXXX")}"
mkdir -p "$layout_work"
"${DART:-dart}" compile exe tool/dump_layout.dart -o "$layout_work/dump_layout"
"${PYTHON:-python3}" - "$layout_work" "$@" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
import unicodedata
from fontTools.ttLib import TTFont

work = Path(sys.argv[1])
root = Path(os.environ.get('LAYOUT_REFERENCE', '/Users/bdero/projects/flutter_scene_root/reference/harfbuzz-14.6.0'))
system = Path('/System/Library/Fonts')
names = ['DecoTypeNastaleeqUrdu.ttc', 'ZitherIndia.otf', 'ZitherIndiaNarrow.otf',
         'SFNS.ttf', 'SFArabic.ttf', 'NotoNastaliq.ttc', 'NotoSerifMyanmar.ttc',
         'MuktaMahee.ttc', 'Kohinoor.ttc']
fonts = [system / name for name in names]
hiragino = next((p for p in system.glob('*.ttc')
                 if unicodedata.normalize('NFC', p.name) == 'ヒラギノ角ゴシック W3.ttc'),
                system / 'ヒラギノ角ゴシック W3.ttc')
fonts.append(hiragino)
fonts += [system / 'Supplemental' / name for name in
          ['Arial Unicode.ttf', 'Tahoma.ttf', 'NotoSansMongolian-Regular.ttf',
           'NotoSansNewa-Regular.ttf', 'STIXTwoText.ttf']]
fonts += sorted(root.glob('test/shape/data/*/fonts/*'))
if len(sys.argv) > 2:
    fonts = [Path(p) for p in sys.argv[2:]]
results = []
for i, path in enumerate(fonts):
    result = dict(font=str(path), face=0, differences=0)
    if not path.is_file():
        result.update(status='missing', error='font absent')
    else:
        try:
            with TTFont(path, fontNumber=0, lazy=True):
                pass
        except Exception as error:
            result.update(status='unopenable', error=f'{type(error).__name__} {error}')
        else:
            dart_path = work / f'{i:04d}.dart'
            oracle_path = work / f'{i:04d}.oracle'
            with dart_path.open('wb') as output:
                dart = subprocess.run([str(work / 'dump_layout'), str(path), '0'],
                                      stdout=output, stderr=subprocess.PIPE)
            with oracle_path.open('wb') as output:
                oracle = subprocess.run([sys.executable, 'tool/layout_oracle.py', str(path), '0'],
                                        stdout=output, stderr=subprocess.PIPE)
            if dart.returncode or oracle.returncode:
                result.update(status='error', dartExit=dart.returncode, oracleExit=oracle.returncode,
                              error=(dart.stderr + oracle.stderr).decode('utf8', 'replace'))
            else:
                diff_path = work / f'{i:04d}.diff'
                with diff_path.open('wb') as output:
                    difference = subprocess.run(['diff', '-u', str(oracle_path), str(dart_path)],
                                                stdout=output, stderr=subprocess.PIPE)
                if difference.returncode > 1:
                    raise RuntimeError(difference.stderr.decode('utf8', 'replace'))
                with diff_path.open() as changes:
                    count = sum(1 for line in changes if line.startswith(('+', '-')) and
                                not line.startswith(('+++', '---')))
                with dart_path.open() as output:
                    lines = sum(1 for _ in output)
                result.update(status='different' if count else 'ok', differences=count,
                              lines=lines, bytes=dart_path.stat().st_size)
                if count == 0:
                    dart_path.unlink()
                    oracle_path.unlink()
                    diff_path.unlink()
    results.append(result)
    print(json.dumps(result, ensure_ascii=False, sort_keys=True), flush=True)
(work / 'results.json').write_text(json.dumps(results, ensure_ascii=False, indent=2) + '\n')
summary = dict(fonts=len(results), matched=sum(r['status'] == 'ok' for r in results),
               different=sum(r['status'] == 'different' for r in results),
               differences=sum(r['differences'] for r in results),
               errors=sum(r['status'] == 'error' for r in results),
               unopenable=sum(r['status'] == 'unopenable' for r in results),
               missing=sum(r['status'] == 'missing' for r in results))
print(json.dumps(summary, sort_keys=True), flush=True)
if summary['different'] or summary['errors'] or summary['missing']:
    sys.exit(1)
PY

#!/usr/bin/env bash
#
# Opts the workspace into shader variants built for the smoke app, merged
# into the workspace pubspec's hooks: user_defines: section. CI only: it
# edits the workspace pubspec in place.
#
#   tools/shader_variants/opt_in.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
python3 - "$ROOT/pubspec.yaml" <<'PY'
import sys

path = sys.argv[1]
defines = [
    'shader_variants: exact',
    'shader_variants_app: examples/smoke_render/',
]
lines = open(path).read().splitlines()

if 'hooks:' not in lines:
    lines += ['', 'hooks:']
hooks = lines.index('hooks:')
section = hooks + 1
while section < len(lines) and lines[section].startswith('  '):
    section += 1
if '  user_defines:' not in lines[hooks:section]:
    lines.insert(section, '  user_defines:')
start = lines.index('  user_defines:', hooks) + 1
end = start
while end < len(lines) and lines[end].startswith('    '):
    end += 1

key = '    scene_world_3d:'
if key in lines[start:end]:
    at = lines.index(key, start) + 1
else:
    lines.insert(end, key)
    at = end + 1
present = set()
scan = at
while scan < len(lines) and lines[scan].startswith('      '):
    present.add(lines[scan].strip().split(':')[0])
    scan += 1
for define in defines:
    if define.split(':')[0] not in present:
        lines.insert(at, f'      {define}')
open(path, 'w').write('\n'.join(lines) + '\n')
PY

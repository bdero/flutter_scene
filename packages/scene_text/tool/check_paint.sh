#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
paint_work="${PAINT_LOG_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/scene-text-paint.XXXXXX")}"
mkdir -p "$paint_work"
trap 'rm -f "$paint_work/paint_oracle" "$paint_work/paint_metadata" "$paint_work/dump_paint"' EXIT
clang -O2 -o "$paint_work/paint_oracle" tool/paint_oracle.c -I/opt/homebrew/include/harfbuzz -L/opt/homebrew/lib -lharfbuzz
clang -O2 -o "$paint_work/paint_metadata" tool/paint_metadata.c -I/opt/homebrew/include/harfbuzz -L/opt/homebrew/lib -lharfbuzz
"${DART:-dart}" compile exe tool/dump_paint.dart -o "$paint_work/dump_paint"
"${PYTHON:-python3}" tool/check_paint.py "$paint_work" "$@"

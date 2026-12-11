#!/usr/bin/env bash
#
# Builds the shader variant fixture (examples/smoke_render's
# integration_test/exact_variants_test.dart) as a release web app, runs it in
# headless Chrome, and fails unless its test passes. Run opt_in.sh first.
# Extra arguments go to `flutter build web`.
#
#   tools/shader_variants/run_web.sh [--dart-define=flutter_scene.webgpu=true]
#
# CHROME_EXECUTABLE names the browser, and CHROME_EXTRA_FLAGS adds flags to
# it, such as the software GL a runner without a GPU needs.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PORT="${PORT:-8197}"
if [[ -n "${CHROME_EXECUTABLE:-}" ]]; then
  CHROME="$CHROME_EXECUTABLE"
elif [[ -x "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ]]; then
  CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
else
  CHROME="google-chrome"
fi

cd "$ROOT/examples/smoke_render"
flutter build web --release \
  -t integration_test/exact_variants_test.dart \
  --dart-define=EXPECT_EXACT_VARIANTS=true "$@"

WORK="$(mktemp -d)"
LOG="$WORK/chrome.log"
python3 -m http.server "$PORT" --directory build/web >/dev/null 2>&1 &
SERVER=$!
# The test's output reaches Chrome's console, which this logs to stderr.
# shellcheck disable=SC2086
"$CHROME" --headless=new --disable-features=MacAppCodeSignClone \
  --user-data-dir="$WORK/profile" --window-size=800,600 \
  --enable-logging=stderr --v=0 ${CHROME_EXTRA_FLAGS:-} \
  "http://localhost:$PORT" >"$LOG" 2>&1 &
BROWSER=$!
# Chrome writes to its profile until it has gone, so wait before removing it,
# and never let the cleanup decide the result.
trap 'kill "$BROWSER" "$SERVER" 2>/dev/null || true
  wait "$BROWSER" "$SERVER" 2>/dev/null || true
  rm -rf "${WORK:?}" 2>/dev/null || true' EXIT

result=timeout
for _ in $(seq 1 100); do
  if grep -aq "All tests passed" "$LOG"; then result=passed; break; fi
  if grep -aqE "Some tests failed|Test failed" "$LOG"; then result=failed; break; fi
  sleep 3
done

grep -a "CONSOLE" "$LOG" | sed 's/.*CONSOLE[^"]*"//; s/", source: .*//' || true
if [[ "$result" != passed ]]; then
  echo "The shader variant fixture $result." >&2
  exit 1
fi

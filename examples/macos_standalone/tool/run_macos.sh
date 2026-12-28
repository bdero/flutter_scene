#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec "${DART:-dart}" run bin/main.dart "$@"

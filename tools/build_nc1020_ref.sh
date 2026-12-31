#!/usr/bin/env bash
# Build the NC1020 core as a headless CLI smoke test on macOS/Linux.
#
# Usage:
#   build_nc1020_ref.sh [OUT]
#   OUT  default /tmp/nc1020_bridge_test
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Boxes/NC1020"
OUT="${1:-/tmp/nc1020_bridge_test}"

DIAG="$ROOT/Boxes/Utils/Diagnostics"

clang++ -std=c++11 -O2 -w -I"$SRC" -I"$DIAG" \
  "$SRC/nc1020.cpp" "$SRC/bridge_test.cpp" -o "$OUT"
echo "built $OUT"

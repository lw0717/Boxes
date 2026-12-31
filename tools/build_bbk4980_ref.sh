#!/usr/bin/env bash
# Build the vendored GPL-3.0 gam4980 core as a headless bridge smoke test.
# The core (src/libretro.c, which #includes s6502.c) is compiled as C11 and
# left unmodified; the C++ bridge satisfies its libretro host callbacks.
#
# Usage:
#   build_bbk4980_ref.sh [OUT]
#   OUT  default /tmp/bbk4980_bridge_test
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Boxes/BBK4980"
OUT="${1:-/tmp/bbk4980_bridge_test}"

BUILD="$(mktemp -d "${TMPDIR:-/tmp}/bbk4980_ref_obj.XXXXXX")"
trap 'rm -rf "$BUILD"' EXIT

DIAG="$ROOT/Boxes/Utils/Diagnostics"

clang -std=c11 -O2 -w -I"$SRC/src" -c "$SRC/src/libretro.c" -o "$BUILD/libretro.o"
clang++ -std=c++11 -O2 -w -I"$SRC" -I"$DIAG" -c "$SRC/bk4980_bridge.cpp" -o "$BUILD/bridge.o"
clang++ -std=c++11 -O2 -w -I"$SRC" -I"$DIAG" -c "$SRC/bridge_test.cpp" -o "$BUILD/test.o"

clang++ "$BUILD/libretro.o" "$BUILD/bridge.o" "$BUILD/test.o" -o "$OUT"
echo "built $OUT"

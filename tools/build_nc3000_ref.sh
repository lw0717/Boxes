#!/usr/bin/env bash
# Build the vendored GPL-3.0 NC3000 reference core as a headless CLI on macOS/Linux.
# The clang portability patches are baked into the vendored sources under
# Boxes/NC3000/ (see Boxes/NC3000/README.md), so this script only compiles.
#
# Usage:
#   build_nc3000_ref.sh [HEADLESS_OUT [BRIDGE_OUT]]
#   HEADLESS_OUT  default /tmp/nc3000_ref_headless
#   BRIDGE_OUT    when given, also build the bridge smoke test to that path
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Boxes/NC3000"
S="$SRC/src_nc3000"
SP="$SRC/spce061a"
OUT="${1:-/tmp/nc3000_ref_headless}"

DIAG="$ROOT/Boxes/Utils/Diagnostics"

# Self-contained SDL shim: the core is GUI/audio-backend agnostic when driven
# through its API, so no SDL2 (or Homebrew) dependency is needed.
SDK_INC="-I$SRC/sdlshim -I$SRC/sdlshim/SDL2"
SDK_LIB=""

CXXFLAGS="-std=c++11 -O2 -pthread -DHANDYPSP -Wno-deprecated-declarations -Wno-write-strings -Wno-narrowing -w"
INCLUDES="-I$S -I$SP/emu -I$SP/host $SDK_INC"

CORE_SOURCES=(
  "$S/headless/main_headless.cpp"
  "$S/nc2000.cpp" "$S/misc/disassembler.cpp" "$S/misc/disassembler_new.cpp"
  "$S/misc/bin_dec.cpp" "$S/cpu_loop.cpp" "$S/cpu_loop_new.cpp"
  "$S/cpu.cpp" "$S/comm.cpp" "$S/mem.cpp" "$S/io.cpp" "$S/io_new.cpp"
  "$S/rom.cpp" "$S/nor.cpp" "$S/nand.cpp" "$S/ram.cpp"
  "$S/dsp/dsp.cpp" "$S/sound.cpp" "$S/cmd.cpp" "$S/console.cpp"
  "$S/ansi/w65c02cpu.cpp" "$S/ansi/w65c02op.cpp"
  "$S/flash_overlay.cpp"
  "$S/NekoDriverIO.cpp" "$S/key_new.cpp" "$S/key.cpp"
  "$S/compare/c6502.cpp" "$S/compare/pc1000bus.cpp" "$S/settings.cpp"
  "$S/spce061_bridge.cpp" "$S/iv_uart.cpp" "$S/misc/irda_link.cpp"
)

C_SOURCES=(
  "$SP/emu/unsp.c"
  "$SP/emu/unsp_jit_x64.c"
  "$SP/emu/spce061a.c"
  "$SP/host/nc3000_dsp.c"
  "$SP/emu/firmware_stub.c"
)

# Unique temp dir per build: avoids collisions with concurrent builds and
# guarantees no stale object files are ever linked.
BUILD="$(mktemp -d "${TMPDIR:-/tmp}/nc3000_ref_obj.XXXXXX")"
trap 'rm -rf "$BUILD"' EXIT
OBJS=()
for c in "${C_SOURCES[@]}"; do
  o="$BUILD/$(basename "$c").o"
  clang -std=c99 -O2 -w -I"$SP/emu" -I"$SP/host" -c "$c" -o "$o"
  OBJS+=("$o")
done

clang++ $CXXFLAGS $INCLUDES "${CORE_SOURCES[@]}" "${OBJS[@]}" $SDK_LIB -o "$OUT"
echo "built $OUT"

# --- bridge smoke test ------------------------------------------------------
if [ $# -ge 2 ]; then
  BRIDGE_OUT="$2"
  # Reuse the core sources but drop the headless main and add the bridge.
  BRIDGE_CORES=()
  for f in "${CORE_SOURCES[@]}"; do
    [ "$(basename "$f")" = "main_headless.cpp" ] || BRIDGE_CORES+=("$f")
  done
  clang++ $CXXFLAGS -I"$SRC" -I"$DIAG" $INCLUDES \
    "$SRC/bridge_test.cpp" "$SRC/nc3000_bridge.cpp" \
    "${BRIDGE_CORES[@]}" "${OBJS[@]}" $SDK_LIB -o "$BRIDGE_OUT"
  echo "built $BRIDGE_OUT"
fi

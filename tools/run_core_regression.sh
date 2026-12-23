#!/usr/bin/env bash
# Local headless regression for all three emulator cores.
# Requires user-supplied ROM dumps under Rom/ (gitignored); never commits ROMs
# or screen captures — golden expectations are SHA-256 hashes of LCD dumps only.
#
# Usage:
#   tools/run_core_regression.sh [--update-golden] [--rom-root DIR]
#
#   --update-golden    regenerate tools/core_golden_hashes.txt from this run
#   --rom-root DIR     ROM root (default: <repo>/Rom)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GOLDEN="$ROOT/tools/core_golden_hashes.txt"
ROM_ROOT="$ROOT/Rom"
UPDATE_GOLDEN='NO'

while [ $# -gt 0 ]; do
  case "$1" in
    --update-golden) UPDATE_GOLDEN='YES'; shift ;;
    --rom-root)
      [ $# -ge 2 ] || { echo "run_core_regression.sh: --rom-root requires a value" >&2; exit 2; }
      ROM_ROOT="$2"; shift 2 ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "run_core_regression.sh: unknown option: $1" >&2; exit 2 ;;
  esac
done

NC1020_ROM="$ROM_ROOT/NC1020/obj_lu.bin"
NC1020_FLS="$ROM_ROOT/NC1020/obj_nc1020.fls"
NC3000_NOR="$ROM_ROOT/NC3000/nc3000.nor"
NC3000_NAND="$ROM_ROOT/NC3000/nc3000.nand"
BBK_DIR="$ROM_ROOT/BBK4980"
BBK_GAME="$BBK_DIR/games/伏魔记.gam"

missing=()
for f in "$NC1020_ROM" "$NC1020_FLS" "$NC3000_NOR" "$NC3000_NAND" \
         "$BBK_DIR/gam4980/8.BIN" "$BBK_DIR/gam4980/E.BIN" "$BBK_GAME"; do
  [ -f "$f" ] || missing+=("$f")
done
if [ ${#missing[@]} -gt 0 ]; then
  echo "run_core_regression.sh: missing ROM dumps (ROMs are gitignored, supply your own):" >&2
  printf '  %s\n' "${missing[@]}" >&2
  exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/boxes_core_reg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/nc1020" "$WORK/bbk_work"

echo "==> building headless bridges"
bash "$ROOT/tools/build_nc1020_ref.sh" "$WORK/nc1020_bridge_test"
bash "$ROOT/tools/build_nc3000_ref.sh" "$WORK/nc3000_headless" "$WORK/nc3000_bridge_test"
bash "$ROOT/tools/build_bbk4980_ref.sh" "$WORK/bbk4980_bridge_test"

echo "==> NC1020 smoke + save/state round-trip"
cp "$NC1020_FLS" "$WORK/nc1020/nor.fls"
"$WORK/nc1020_bridge_test" "$NC1020_ROM" "$WORK/nc1020/nor.fls" \
  "$WORK/nc1020/state.sts" 1000 "$WORK/nc1020.pgm"
"$WORK/nc1020_bridge_test" --savetest "$NC1020_ROM" "$WORK/nc1020/nor.fls" \
  "$WORK/nc1020/state.sts" 1000

echo "==> NC3000 headless + bridge smoke"
"$WORK/nc3000_headless" "${NC3000_NOR%.nor}" --ms 1000 --dump-lcd "$WORK/nc3000_ref.bmp"
"$WORK/nc3000_bridge_test" "$NC3000_NOR" "$NC3000_NAND" "" 1000 "$WORK/nc3000.pgm"

echo "==> BBK4980 frames / keys / keymap / savetest / verify"
"$WORK/bbk4980_bridge_test" "$BBK_DIR" 60 "$WORK/bbk4980.pbm"
"$WORK/bbk4980_bridge_test" --keys "$BBK_DIR" 60 "$WORK/bbk4980_keys.pbm"
"$WORK/bbk4980_bridge_test" --keymap "$BBK_DIR"
"$WORK/bbk4980_bridge_test" --savetest "$BBK_DIR" "$BBK_GAME" "$WORK/bbk_work"
"$WORK/bbk4980_bridge_test" --verify "$BBK_DIR" "$WORK/bbk_work"

hash_file() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

new_golden="$WORK/core_golden_hashes.txt"
{
  echo "# Golden SHA-256 hashes of LCD dumps produced by tools/run_core_regression.sh."
  echo "# Update only with --update-golden when core behavior intentionally changes."
  echo "nc1020_pgm=$(hash_file "$WORK/nc1020.pgm")"
  echo "nc3000_pgm=$(hash_file "$WORK/nc3000.pgm")"
  echo "bbk4980_pbm=$(hash_file "$WORK/bbk4980.pbm")"
  echo "bbk4980_keys_pbm=$(hash_file "$WORK/bbk4980_keys.pbm")"
} > "$new_golden"

if [ "$UPDATE_GOLDEN" = 'YES' ] || [ ! -f "$GOLDEN" ]; then
  cp "$new_golden" "$GOLDEN"
  echo "==> golden hashes written to $GOLDEN"
else
  echo "==> checking golden LCD hashes"
  if diff -u "$GOLDEN" "$new_golden"; then
    echo "==> golden hashes match"
  else
    echo "run_core_regression.sh: LCD golden mismatch (see diff above)" >&2
    exit 1
  fi
fi

echo "run_core_regression.sh: PASS"

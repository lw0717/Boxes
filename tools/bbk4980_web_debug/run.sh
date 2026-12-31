#!/usr/bin/env bash
# 编译并启动 BBK4980 本地交互调试模拟器。
# 使用与 App 相同的 vendored gam4980 核心和 bk4980_bridge，方便在浏览器里复现按键/画面问题。
#
# 用法：
#   tools/bbk4980_web_debug/run.sh [ROM目录]
#   ROM目录 默认 <repo>/Rom/BBK4980，也可用环境变量 BK4980_ROMDIR 指定
#   端口默认 18765，可用环境变量 BK4980_PORT 覆盖
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
SRC="$ROOT/Boxes/BBK4980"

BUILD="$(mktemp -d "${TMPDIR:-/tmp}/bbk4980_web_obj.XXXXXX")"
trap 'rm -rf "$BUILD"' EXIT

DIAG="$ROOT/Boxes/Utils/Diagnostics"

clang -std=c11 -O2 -w -I"$SRC/src" -c "$SRC/src/libretro.c" -o "$BUILD/libretro.o"
clang++ -std=c++11 -O2 -w -I"$SRC" -I"$DIAG" -c "$SRC/bk4980_bridge.cpp" -o "$BUILD/bridge.o"
clang++ -std=c++11 -O2 -w -I"$SRC" -c "$DIR/wrapper.cpp" -o "$BUILD/wrapper.o"
clang++ -std=c++11 -O2 -w -dynamiclib "$BUILD/libretro.o" "$BUILD/bridge.o" "$BUILD/wrapper.o" \
    -o "$DIR/libbk4980.dylib"

exec python3 "$DIR/server.py" "$@"

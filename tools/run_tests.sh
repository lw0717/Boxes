#!/usr/bin/env bash
# One-command automated test entry point for Boxes.
# Regenerates the Xcode project from project.yml (single source of truth) and
# runs the XCTest suite on the iOS Simulator: no signing, real device, or ROM
# dumps required.
#
# Usage:
#   tools/run_tests.sh [--destination DEST] [--coverage] [--skip-generate]
#                      [--ui] [--filter TEST] [--core]
#
#   --destination DEST   xcodebuild destination (default: auto-pick an available iPhone simulator)
#   --coverage           enable code coverage in the .xcresult
#   --skip-generate      skip `xcodegen generate`
#   --ui                 also run BoxesUITests (default: unit tests only; UI tests add ~90s)
#   --filter TEST        run only matching BoxesTests case, e.g. LWWQXRomPoolTests or
#                        LWWQXRomPoolTests/testPoolEntriesReportMachineBySlotThenExtension
#   --core               also run tools/run_core_regression.sh (needs local Rom/)
#
# Environment:
#   KEEP_XCRESULT=N      keep the N newest result bundles (default 5; 0 = keep all)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DESTINATION=''
COVERAGE='NO'
GENERATE='YES'
RUN_UI='NO'
FILTER=''
RUN_CORE='NO'
START_TS=$(date +%s)

pick_simulator() {
  xcrun simctl list devices available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)
candidates = []
for runtime, devices in data.get("devices", {}).items():
    if "iOS" not in runtime:
        continue
    for dev in devices:
        name = dev.get("name", "")
        if dev.get("isAvailable") and name.startswith("iPhone"):
            candidates.append((runtime, name))
# Prefer a plain/small iPhone model over Pro Max for faster runs.
candidates.sort(key=lambda x: (1 if "Pro Max" not in x[1] else 0, x[0]), reverse=True)
for preferred in ("iPhone 17", "iPhone 16", "iPhone 15"):
    for runtime, name in candidates:
        if name == preferred:
            print(name)
            sys.exit(0)
if candidates:
    print(candidates[0][1])
'
}

prune_old_results() {
  local keep="${KEEP_XCRESULT:-5}"
  if [ "$keep" = '0' ]; then return; fi
  case "$keep" in
    ''|*[!0-9]*) echo "run_tests.sh: invalid KEEP_XCRESULT=$keep" >&2; return ;;
  esac
  local name count=0
  while IFS= read -r name; do
    [ -d "$RESULT_DIR/$name" ] || continue
    count=$((count + 1))
    if [ "$count" -gt "$keep" ]; then
      # Pruning is best-effort: a permission/safety hook must not turn a
      # passing test run into a non-zero exit code.
      rm -rf "$RESULT_DIR/$name" || echo "run_tests.sh: could not prune $name" >&2
    fi
  done < <(ls -1t "$RESULT_DIR" | grep '\.xcresult$' || true)
}

while [ $# -gt 0 ]; do
  case "$1" in
    --destination)
      [ $# -ge 2 ] || { echo "run_tests.sh: --destination requires a value" >&2; exit 2; }
      DESTINATION="$2"; shift 2 ;;
    --coverage) COVERAGE='YES'; shift ;;
    --skip-generate) GENERATE='NO'; shift ;;
    --ui) RUN_UI='YES'; shift ;;
    --filter)
      [ $# -ge 2 ] || { echo "run_tests.sh: --filter requires a value" >&2; exit 2; }
      FILTER="$2"; shift 2 ;;
    --core) RUN_CORE='YES'; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "run_tests.sh: unknown option: $1" >&2; exit 2 ;;
  esac
done

if [ "$GENERATE" = 'YES' ]; then
  if ! command -v xcodegen >/dev/null 2>&1; then
    echo "run_tests.sh: xcodegen not found; install with: brew install xcodegen" >&2
    exit 1
  fi
  (cd "$ROOT" && xcodegen generate)
fi

if [ -z "$DESTINATION" ]; then
  SIM_NAME="$(pick_simulator)" || {
    echo "run_tests.sh: no available iPhone simulator found; pass --destination explicitly" >&2
    exit 1
  }
  DESTINATION="platform=iOS Simulator,name=$SIM_NAME"
fi

RESULT_DIR="${RESULT_DIR:-$ROOT/build/TestResults}"
mkdir -p "$RESULT_DIR"
RESULT_BUNDLE="$RESULT_DIR/Boxes-$(date '+%Y%m%d-%H%M%S').xcresult"

ONLY_TESTING=()
if [ -n "$FILTER" ]; then
  ONLY_TESTING+=("-only-testing:BoxesTests/$FILTER")
else
  ONLY_TESTING+=("-only-testing:BoxesTests")
fi
if [ "$RUN_UI" = 'YES' ]; then
  ONLY_TESTING+=("-only-testing:BoxesUITests")
fi

echo "run_tests.sh: xcodebuild test -destination '$DESTINATION' ${ONLY_TESTING[*]}"
xcodebuild -project "$ROOT/Boxes.xcodeproj" -scheme Boxes \
  -configuration Debug -destination "$DESTINATION" \
  -resultBundlePath "$RESULT_BUNDLE" \
  -enableCodeCoverage "$COVERAGE" \
  "${ONLY_TESTING[@]}" \
  CODE_SIGNING_ALLOWED=NO test

ELAPSED=$(( $(date +%s) - START_TS ))
echo "run_tests.sh: PASS (${ELAPSED}s, result bundle: $RESULT_BUNDLE)"
prune_old_results

if [ "$RUN_CORE" = 'YES' ]; then
  bash "$ROOT/tools/run_core_regression.sh"
fi

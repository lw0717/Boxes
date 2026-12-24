#!/usr/bin/env bash
# One-command automated test entry point for Boxes.
# Regenerates the Xcode project from project.yml (single source of truth) and
# runs the XCTest suite on the iOS Simulator: no signing, real device, or ROM
# dumps required.
#
# Usage:
#   tools/run_tests.sh [--destination DEST] [--coverage] [--skip-generate]
#                      [--ui] [--filter TEST] [--result-bundle PATH] [--core]
#
#   --destination DEST   xcodebuild destination (default: auto-pick an available iPhone simulator)
#   --coverage           enable code coverage
#   --skip-generate      skip `xcodegen generate`
#   --ui                 also run BoxesUITests (default: unit tests only; UI tests add ~90s)
#   --filter TEST        run only matching BoxesTests case, e.g. LWWQXRomPoolTests or
#                        LWWQXRomPoolTests/testPoolEntriesReportMachineBySlotThenExtension
#   --result-bundle PATH write an .xcresult to PATH (must not already exist;
#                        default: let Xcode manage results in DerivedData)
#   --core               also run tools/run_core_regression.sh (needs local Rom/)
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DESTINATION=''
COVERAGE='NO'
GENERATE='YES'
RUN_UI='NO'
FILTER=''
RESULT_BUNDLE=''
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
            candidates.append((runtime, name, dev.get("udid", "")))
# Prefer a plain/small iPhone model over Pro Max for faster runs.
candidates.sort(key=lambda x: (1 if "Pro Max" not in x[1] else 0, x[0]), reverse=True)
for preferred in ("iPhone 17", "iPhone 16", "iPhone 15"):
    for runtime, name, udid in candidates:
        if name == preferred:
            print(name + "\t" + udid)
            sys.exit(0)
if candidates:
    print(candidates[0][1] + "\t" + candidates[0][2])
    sys.exit(0)
sys.exit(1)
'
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
    --result-bundle)
      [ $# -ge 2 ] || { echo "run_tests.sh: --result-bundle requires a value" >&2; exit 2; }
      RESULT_BUNDLE="$2"; shift 2 ;;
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
  SIM_INFO="$(pick_simulator)" || {
    echo "run_tests.sh: no available iPhone simulator found; pass --destination explicitly" >&2
    exit 1
  }
  SIM_NAME="${SIM_INFO%%$'\t'*}"
  SIM_UDID="${SIM_INFO##*$'\t'}"
  DESTINATION="platform=iOS Simulator,name=$SIM_NAME"
  # Keep the simulator booted between runs: xcodebuild saves ~5-8s when it
  # does not have to cold-boot the device, and leaves a booted device running.
  # `-b` boots the device if needed and blocks until it is ready.
  if [ -n "$SIM_UDID" ]; then
    if ! xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null 2>&1; then
      echo "run_tests.sh: could not pre-boot simulator $SIM_NAME ($SIM_UDID); xcodebuild will try again" >&2
    fi
  fi
fi

ONLY_TESTING=()
if [ -n "$FILTER" ]; then
  ONLY_TESTING+=("-only-testing:BoxesTests/$FILTER")
else
  ONLY_TESTING+=("-only-testing:BoxesTests")
fi
if [ "$RUN_UI" = 'YES' ]; then
  ONLY_TESTING+=("-only-testing:BoxesUITests")
fi

XCB_ARGS=(
  -project "$ROOT/Boxes.xcodeproj" -scheme Boxes
  -configuration Debug -destination "$DESTINATION"
)
if [ -n "$RESULT_BUNDLE" ]; then
  mkdir -p "$(dirname "$RESULT_BUNDLE")"
  XCB_ARGS+=("-resultBundlePath" "$RESULT_BUNDLE")
fi
XCB_ARGS+=(
  -enableCodeCoverage "$COVERAGE"
  "${ONLY_TESTING[@]}"
  CODE_SIGNING_ALLOWED=NO test
)

echo "run_tests.sh: xcodebuild test -destination '$DESTINATION' ${ONLY_TESTING[*]}"
xcodebuild "${XCB_ARGS[@]}"

ELAPSED=$(( $(date +%s) - START_TS ))
if [ -n "$RESULT_BUNDLE" ]; then
  echo "run_tests.sh: PASS (${ELAPSED}s, result bundle: $RESULT_BUNDLE)"
else
  echo "run_tests.sh: PASS (${ELAPSED}s)"
fi

if [ "$RUN_CORE" = 'YES' ]; then
  bash "$ROOT/tools/run_core_regression.sh"
fi

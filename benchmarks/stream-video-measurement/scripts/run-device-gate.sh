#!/bin/zsh
set -euo pipefail

HARNESS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLAN="$HARNESS_ROOT/Plans/whole-mov-gate.json"
BUILD_ROOT="${STREAM_MEASUREMENT_BUILD_ROOT:-${TMPDIR:-/tmp}/myclick-stream-video-measurement-device}"
PROJECT_DIR="$BUILD_ROOT/project"
DERIVED_DATA="$BUILD_ROOT/DerivedData"
BUNDLE_ID="camera.myclick.stream-video-measurement"

usage() {
  printf '%s\n' \
    "Usage:" \
    "  $0 inspect <device>" \
    "  $0 build" \
    "  $0 install <device>" \
    "  $0 prepare <device>" \
    "  $0 run-one <device> <case> <iteration> [scenario] [pressure-bytes] [thermal]" \
    "  $0 run-warm <device> <case> [iterations] [scenario] [pressure-bytes] [thermal]" \
    "  $0 run-cold <device> <case> [iterations] [scenario] [pressure-bytes] [thermal]" \
    "  $0 export <device> <destination>" \
    "  $0 cleanup <device>" \
    "  $0 allocation-probe <device>" \
    "" \
    "Install and launch commands require MYCLICK_MEASUREMENT_DEVICE_APPROVED=YES." \
    "The allocation probe also requires MYCLICK_DESTRUCTIVE_PROBE_APPROVED=YES."
}

require_device_approval() {
  if [[ "${MYCLICK_MEASUREMENT_DEVICE_APPROVED:-}" != "YES" ]]; then
    printf '%s\n' "Refusing device mutation: set MYCLICK_MEASUREMENT_DEVICE_APPROVED=YES only after active QA ends." >&2
    exit 64
  fi
}

metadata_json() {
  local device="$1"
  local output
  output="$(mktemp "${TMPDIR:-/tmp}/stream-device-details.XXXXXX.json")"
  xcrun devicectl device info details --device "$device" --json-output "$output" --quiet
  printf '%s\n' "$output"
}

metadata_value() {
  local json="$1"
  local key="$2"
  python3 - "$json" "$key" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    payload = json.load(handle)
target = sys.argv[2]

def walk(value):
    if isinstance(value, dict):
        if target in value and not isinstance(value[target], (dict, list)):
            return str(value[target])
        for child in value.values():
            found = walk(child)
            if found is not None:
                return found
    elif isinstance(value, list):
        for child in value:
            found = walk(child)
            if found is not None:
                return found
    return None

result = walk(payload)
if result is None:
    raise SystemExit(f"missing metadata key: {target}")
print(result)
PY
}

verify_minimum_gate_device() {
  local device="$1"
  local metadata product os required_os
  metadata="$(metadata_json "$device")"
  product="$(metadata_value "$metadata" productType)"
  os="$(metadata_value "$metadata" osVersionNumber)"
  required_os="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["minimumDevice"]["minimumOSVersion"])' "$PLAN")"
  rm -f "$metadata"

  python3 - "$PLAN" "$product" "$os" <<'PY'
import json
import sys

plan = json.load(open(sys.argv[1], encoding="utf-8"))
product = sys.argv[2]
os_version = sys.argv[3]
minimum = plan["minimumDevice"]
required = minimum["minimumOSVersion"].split(".")[:2]
actual = os_version.split(".")[:2]

if product not in minimum["productTypes"]:
    raise SystemExit(
        f"{product} is not an iPhone 12/A14 product type; it cannot clear the minimum-device gate"
    )
if actual != required:
    raise SystemExit(
        f"iOS {os_version} is not the current minimum iOS {minimum['minimumOSVersion']}.x; "
        "this run would be observational only"
    )
print(f"Gate device verified: {product}, iOS {os_version}")
PY
}

revision() {
  local value
  value="$(git -C "$HARNESS_ROOT" rev-parse --short HEAD)"
  if [[ -n "$(git -C "$HARNESS_ROOT" status --short)" ]]; then
    value="${value}-dirty"
  fi
  printf '%s\n' "$value"
}

build_release() {
  mkdir -p "$PROJECT_DIR" "$DERIVED_DATA"
  xcodegen generate \
    --spec "$HARNESS_ROOT/project.yml" \
    --project "$PROJECT_DIR" \
    --project-root "$HARNESS_ROOT"
  xcodebuild build \
    -project "$PROJECT_DIR/StreamVideoMeasurement.xcodeproj" \
    -scheme StreamVideoMeasurement \
    -configuration Release \
    -destination "generic/platform=iOS" \
    -derivedDataPath "$DERIVED_DATA" \
    -allowProvisioningUpdates \
    HARNESS_GIT_REVISION="$(revision)"
}

app_path() {
  printf '%s\n' "$DERIVED_DATA/Build/Products/Release-iphoneos/StreamVideoMeasurement.app"
}

ensure_built() {
  if [[ ! -d "$(app_path)" ]]; then
    build_release
  fi
}

launch_measurement() {
  local device="$1"
  shift
  xcrun devicectl device process launch \
    --device "$device" \
    --terminate-existing \
    --console \
    --timeout 900 \
    "$BUNDLE_ID" "$@"
}

command="${1:-}"
case "$command" in
  inspect)
    [[ $# -eq 2 ]] || { usage; exit 64; }
    xcrun devicectl device info details --device "$2"
    metadata="$(metadata_json "$2")"
    product="$(metadata_value "$metadata" productType)"
    os="$(metadata_value "$metadata" osVersionNumber)"
    rm -f "$metadata"
    printf '%s\n' "Observed: $product on iOS $os"
    if ! verify_minimum_gate_device "$2"; then
      printf '%s\n' "This device may run an observational benchmark but cannot clear PROTOCOL.md 11.2.1." >&2
      exit 2
    fi
    ;;

  build)
    [[ $# -eq 1 ]] || { usage; exit 64; }
    build_release
    ;;

  install)
    [[ $# -eq 2 ]] || { usage; exit 64; }
    require_device_approval
    verify_minimum_gate_device "$2"
    ensure_built
    xcrun devicectl device install app --device "$2" "$(app_path)"
    ;;

  prepare)
    [[ $# -eq 2 ]] || { usage; exit 64; }
    require_device_approval
    verify_minimum_gate_device "$2"
    launch_measurement "$2" --prepare-fixtures
    ;;

  run-one)
    (( $# >= 4 )) || { usage; exit 64; }
    require_device_approval
    verify_minimum_gate_device "$2"
    scenario="${5:-baseline}"
    pressure="${6:-0}"
    thermal="${7:-nominal}"
    launch_measurement "$2" \
      --run-one --case "$3" --mode cold --iteration "$4" \
      --scenario "$scenario" --pressure-bytes "$pressure" --expected-thermal "$thermal"
    ;;

  run-warm)
    (( $# >= 3 )) || { usage; exit 64; }
    require_device_approval
    verify_minimum_gate_device "$2"
    iterations="${4:-100}"
    scenario="${5:-baseline}"
    pressure="${6:-0}"
    thermal="${7:-nominal}"
    launch_measurement "$2" \
      --run-warm --case "$3" --iterations "$iterations" \
      --scenario "$scenario" --pressure-bytes "$pressure" --expected-thermal "$thermal"
    ;;

  run-cold)
    (( $# >= 3 )) || { usage; exit 64; }
    require_device_approval
    verify_minimum_gate_device "$2"
    iterations="${4:-100}"
    scenario="${5:-baseline}"
    pressure="${6:-0}"
    thermal="${7:-nominal}"
    for (( iteration = 0; iteration < iterations; iteration++ )); do
      launch_measurement "$2" \
        --run-one --case "$3" --mode cold --iteration "$iteration" \
        --scenario "$scenario" --pressure-bytes "$pressure" --expected-thermal "$thermal"
    done
    ;;

  export)
    [[ $# -eq 3 ]] || { usage; exit 64; }
    mkdir -p "$3"
    xcrun devicectl device copy from \
      --device "$2" \
      --domain-type appDataContainer \
      --domain-identifier "$BUNDLE_ID" \
      --source "Documents/stream-video-measurement" \
      --destination "$3"
    if [[ -f "$3/whole-mov-records.jsonl" ]]; then
      shasum -a 256 "$3/whole-mov-records.jsonl"
    fi
    ;;

  cleanup)
    [[ $# -eq 2 ]] || { usage; exit 64; }
    require_device_approval
    verify_minimum_gate_device "$2"
    launch_measurement "$2" --cleanup
    ;;

  allocation-probe)
    [[ $# -eq 2 ]] || { usage; exit 64; }
    require_device_approval
    verify_minimum_gate_device "$2"
    if [[ "${MYCLICK_DESTRUCTIVE_PROBE_APPROVED:-}" != "YES" ]]; then
      printf '%s\n' "Refusing intentional jetsam probe without MYCLICK_DESTRUCTIVE_PROBE_APPROVED=YES." >&2
      exit 64
    fi
    launch_measurement "$2" --allocation-probe --i-understand-jetsam-will-terminate || true
    launch_measurement "$2" --recover-allocation-probe
    ;;

  *)
    usage
    exit 64
    ;;
esac

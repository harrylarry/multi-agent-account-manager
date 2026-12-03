#!/usr/bin/env bash
set -euo pipefail

project=$1
scheme=$2
architecture=$3
runtime=com.apple.CoreSimulator.SimRuntime.iOS-26-2
destinations="$RUNNER_TEMP/xcode-destinations.txt"

runtime_devices() {
  xcrun simctl list devices available --json | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for device in devices.get(sys.argv[1], []):
    if device["name"].startswith("iPhone") and sys.argv[2] in device:
        print(device[sys.argv[2]])
' "$runtime" "$1"
}

find_destination() {
  if ! xcodebuild -project "$project" -scheme "$scheme" ARCHS="$architecture" ONLY_ACTIVE_ARCH=YES \
    -showdestinations > "$destinations" 2>&1; then
    return
  fi
  local eligible candidate
  eligible=$(sed -nE '/Available destinations/,/Ineligible destinations/{
    /platform:iOS Simulator/s/.*id:([[:xdigit:]-]{36}),.*/\1/p
  }' "$destinations")
  for candidate in "$@"; do
    if [[ -n "$candidate" ]] && grep -Fxq "$candidate" <<< "$eligible"; then
      printf '%s\n' "$candidate"
      return
    fi
  done
}

candidates=()
while IFS= read -r candidate; do
  if [[ -n "$candidate" ]]; then candidates+=("$candidate"); fi
done <<< "$(runtime_devices udid)"
device=$(find_destination "${candidates[@]:-}")
if [[ -z "$device" ]]; then
  types=$(runtime_devices deviceTypeIdentifier)
  device_type=${types%%$'\n'*}
  device_type=${device_type:-com.apple.CoreSimulator.SimDeviceType.iPhone-17}
  # A listed simulator can still be absent from this project's eligible destinations.
  if fresh=$(xcrun simctl create "Diehao CI" "$device_type" "$runtime"); then
    xcrun simctl bootstatus "$fresh" -b >&2
    device=$(find_destination "$fresh")
  fi
fi
if [[ -z "$device" ]]; then
  cat "$destinations" >&2
  echo "Xcode exposed no eligible iOS 26.2 iPhone simulator for $scheme." >&2
  exit 1
fi
xcrun simctl bootstatus "$device" -b >&2
printf '%s\n' "$device"

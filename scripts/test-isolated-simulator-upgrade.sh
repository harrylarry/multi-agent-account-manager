#!/usr/bin/env bash
set -euo pipefail
trap 'echo "Migration verification failed at script line $LINENO" >&2' ERR

bundle=com.ldjx.accountmanager.migration-test
arch=$(uname -m)
build() (
  cd "$1"
  local derived="$RUNNER_TEMP/MigrationSimulator-$2"
  sed "s/\"ARCHS\[sdk=iphonesimulator\*\]\": arm64/\"ARCHS[sdk=iphonesimulator*]\": $arch/" \
    swift-host/project.yml > swift-host/project-isolated-simulator.yml
  xcodegen generate --spec swift-host/project-isolated-simulator.yml
  xcodebuild -project swift-host/DiehaoManager.xcodeproj -scheme DiehaoManager -configuration Release \
    -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$derived" ARCHS="$arch" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
    PRODUCT_BUNDLE_IDENTIFIER="$bundle" CURRENT_PROJECT_VERSION="$2" build
  local plist="$derived/Build/Products/Release-iphonesimulator/DiehaoManager.app/Info.plist"
  test "$(plutil -extract CFBundleIdentifier raw "$plist")" = "$bundle"
  test "$(plutil -extract CFBundleVersion raw "$plist")" = "$2"
)

build migration-baseline 2
build . 3
device=$(xcrun simctl list devices available --json | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next(d["udid"] for runtime, rows in devices.items() if runtime.endswith(".iOS-26-2")
           for d in rows if d["name"].startswith("iPhone")))
')
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$RUNNER_TEMP/MigrationSimulator-2/Build/Products/Release-iphonesimulator/DiehaoManager.app"
xcrun simctl launch "$device" "$bundle"
xcrun simctl terminate "$device" "$bundle"
baseline=$(xcrun simctl get_app_container "$device" "$bundle" data)
python3 scripts/check-isolated-migration-data.py seed "$baseline"
echo 'Installed baseline and seeded its simulator data container.'

xcrun simctl install "$device" "$RUNNER_TEMP/MigrationSimulator-3/Build/Products/Release-iphonesimulator/DiehaoManager.app"
candidate=$(xcrun simctl get_app_container "$device" "$bundle" data)
# CoreSimulator can relocate a container during install. Check the retained data directly.
python3 scripts/check-isolated-migration-data.py preserved "$candidate"
echo 'Installed candidate over the baseline and verified data before candidate launch.'
xcrun simctl launch "$device" "$bundle"
for ((attempt=0; attempt<30; attempt++)); do
  if digest=$(python3 scripts/check-isolated-migration-data.py verify "$candidate" 2> "$RUNNER_TEMP/migration-check.log"); then
    break
  fi
  sleep 1
done
if [[ -z "$digest" ]]; then
  cat "$RUNNER_TEMP/migration-check.log" >&2
  exit 1
fi
xcrun simctl terminate "$device" "$bundle"
xcrun simctl launch "$device" "$bundle"
# launch returns before the app delegate runs on a loaded runner.
sleep 3
test "$digest" = "$(python3 scripts/check-isolated-migration-data.py verify "$candidate")"
xcrun simctl terminate "$device" "$bundle"
echo 'PASS: account metadata and cache retained, retired files removed, ordinary attempt preserved as UNKNOWN.'

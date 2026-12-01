#!/usr/bin/env bash
set -euo pipefail

extra=()
if [[ "${1:-}" == --diagnostics ]]; then
  extra+=('SWIFT_ACTIVE_COMPILATION_CONDITIONS=DIEHAO_DIAGNOSTICS')
fi

build_sha=$(git rev-parse HEAD)
xcodebuild -project swift-host/DiehaoManager.xcodeproj -scheme DiehaoManager \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$RUNNER_TEMP/SwiftPreview" ARCHS=arm64 CODE_SIGNING_ALLOWED=NO \
  DIEHAO_GIT_SHA="$build_sha" "${extra[@]}" build

app="$RUNNER_TEMP/SwiftPreview/Build/Products/Release-iphoneos/DiehaoManager.app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = com.ldjx.accountmanager.migration-preview
test "$(lipo -archs "$app/DiehaoManager")" = arm64
test "$(plutil -extract DiehaoGitSHA raw "$app/Info.plist")" = "$build_sha"
plutil -extract DiehaoTestCatalogVersion raw -expect integer "$app/Info.plist"
test ! -d "$app/Assets"
test -z "$(find "$app" -type f \( -name '*.html' -o -name '*.css' -o -name '*.js' \) -print -quit)"
symbols=$(nm "$app/DiehaoManager")
if grep -E 'diehao_manager_|diehao_with_account_write_lock' <<< "$symbols"; then
  echo 'The Swift app unexpectedly links the old Rust bridge.'
  exit 1
fi

mkdir -p "$RUNNER_TEMP/SwiftIPA/Payload"
cp -R "$app" "$RUNNER_TEMP/SwiftIPA/Payload/"
cd "$RUNNER_TEMP/SwiftIPA"
ditto -c -k --keepParent Payload ../diehao-swift-preview-unsigned.ipa
cd "$RUNNER_TEMP"
shasum -a 256 diehao-swift-preview-unsigned.ipa > diehao-swift-preview-unsigned.ipa.sha256

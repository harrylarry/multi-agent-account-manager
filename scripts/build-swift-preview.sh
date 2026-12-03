#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == --diagnostics ]]; then
  set -- SWIFT_ACTIVE_COMPILATION_CONDITIONS=DIEHAO_DIAGNOSTICS
fi

build_sha=$(git rev-parse HEAD)
preview_bundle_id=com.ldjx.accountmanager.migration-preview
xcodebuild -project swift-host/DiehaoManager.xcodeproj -scheme DiehaoManager \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$RUNNER_TEMP/SwiftPreview" ARCHS=arm64 CODE_SIGNING_ALLOWED=NO \
  DIEHAO_GIT_SHA="$build_sha" "$@" PRODUCT_BUNDLE_IDENTIFIER="$preview_bundle_id" build

app="$RUNNER_TEMP/SwiftPreview/Build/Products/Release-iphoneos/DiehaoManager.app"
actual_bundle_id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
if [[ "$actual_bundle_id" != "$preview_bundle_id" ]]; then
  echo "Preview app bundle identifier is $actual_bundle_id; expected $preview_bundle_id." >&2
  exit 1
fi
test "$(lipo -archs "$app/DiehaoManager")" = arm64
test "$(plutil -extract DiehaoGitSHA raw "$app/Info.plist")" = "$build_sha"
test "$(plutil -extract MinimumOSVersion raw "$app/Info.plist")" = 26.0
plutil -extract DiehaoTestCatalogVersion raw -expect integer "$app/Info.plist"
test ! -e "$app/_CodeSignature"
test ! -e "$app/embedded.mobileprovision"
load_commands=$(otool -l "$app/DiehaoManager")
if grep -q 'cmd LC_CODE_SIGNATURE' <<< "$load_commands"; then
  echo 'The Swift preview unexpectedly contains a code signature.'
  exit 1
fi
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

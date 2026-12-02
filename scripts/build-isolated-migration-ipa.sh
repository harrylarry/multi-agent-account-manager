#!/usr/bin/env bash
set -euo pipefail

generation=${1:?Expected baseline or candidate}
source_sha=${2:?Expected source Git SHA}
test "$(git rev-parse HEAD)" = "$source_sha"
bundle=com.ldjx.accountmanager.migration-test
case "$generation" in
  baseline) build_number=2 ;;
  candidate) build_number=3 ;;
  *) echo 'Expected baseline or candidate' >&2; exit 2 ;;
esac

xcodegen generate --spec swift-host/project.yml
derived="$RUNNER_TEMP/SwiftMigration-$generation"
set -- xcodebuild -project swift-host/DiehaoManager.xcodeproj -scheme DiehaoManager \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$derived" ARCHS=arm64 CODE_SIGNING_ALLOWED=NO \
  PRODUCT_BUNDLE_IDENTIFIER="$bundle" INFOPLIST_KEY_CFBundleDisplayName='叠号隔离迁移' \
  CURRENT_PROJECT_VERSION="$build_number" DIEHAO_GIT_SHA="$source_sha"
if [[ "$generation" == candidate ]]; then
  set -- "$@" SWIFT_ACTIVE_COMPILATION_CONDITIONS=DIEHAO_DIAGNOSTICS
fi
"$@" build

app="$derived/Build/Products/Release-iphoneos/DiehaoManager.app"
plist="$app/Info.plist"
test "$(plutil -extract CFBundleIdentifier raw "$plist")" = "$bundle"
test "$(plutil -extract CFBundleDisplayName raw "$plist")" = '叠号隔离迁移'
test "$(plutil -extract CFBundleVersion raw "$plist")" = "$build_number"
test "$(lipo -archs "$app/DiehaoManager")" = arm64
test ! -e "$app/_CodeSignature"
test ! -e "$app/embedded.mobileprovision"
test ! -d "$app/Assets"

if [[ "$generation" == baseline ]]; then
  # The released baseline predates diagnostics. Stamp its provenance on the unsigned bundle.
  plutil -insert DiehaoGitSHA -string "$source_sha" "$plist"
else
  plutil -extract DiehaoTestCatalogVersion raw -expect integer "$plist"
fi
test "$(plutil -extract DiehaoGitSHA raw "$plist")" = "$source_sha"

payload="$RUNNER_TEMP/MigrationPayload-$generation"
mkdir -p "$payload/Payload"
cp -R "$app" "$payload/Payload/"
ipa="diehao-migration-test-$generation-unsigned.ipa"
ditto -c -k --keepParent "$payload/Payload" "$RUNNER_TEMP/$ipa"
cd "$RUNNER_TEMP"
shasum -a 256 "$ipa" > "$ipa.sha256"
printf '%s `%s` · `%s` · build %s\n' "$generation" "$source_sha" "$bundle" "$build_number" >> "$GITHUB_STEP_SUMMARY"

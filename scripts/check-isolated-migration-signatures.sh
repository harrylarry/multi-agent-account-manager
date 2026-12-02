#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo 'Usage: bash check-isolated-migration-signatures.sh BASELINE.app CANDIDATE.app DAILY.app' >&2
  exit 2
fi
if [[ $(uname -s) != Darwin ]] || ! command -v codesign >/dev/null || ! command -v python3 >/dev/null; then
  echo 'UNVERIFIED: macOS codesign and Python 3 are required' >&2
  exit 2
fi

script_dir=$(cd -- "$(dirname -- "$0")" && pwd)
umask 077
evidence=$(mktemp -d)
trap 'rm -f -- "$evidence/baseline.plist" "$evidence/candidate.plist" "$evidence/daily.plist"; rmdir -- "$evidence"' EXIT

check_app() {
  local label=$1 app=$2
  if ! codesign --verify --strict "$app" >/dev/null 2>&1; then
    echo "FAIL: $label signature verification failed" >&2
    exit 1
  fi
  if ! codesign -d --entitlements :- "$app" >"$evidence/$label.plist" 2>/dev/null; then
    echo "UNVERIFIED: $label effective entitlements unavailable" >&2
    exit 2
  fi
}

check_app baseline "$1"
check_app candidate "$2"
check_app daily "$3"
python3 - "$1/Info.plist" "$2/Info.plist" <<'PY'
import plistlib
import sys
from xml.parsers.expat import ExpatError

expected = (('2', '6fef3051b40df5934ef0653b440b4caa370f5a0e'),
            ('3', '0db9174ce33848543f2e7d120f2ea58ba98be408'))
for path, (build, sha) in zip(sys.argv[1:], expected):
    try:
        with open(path, 'rb') as stream:
            info = plistlib.load(stream)
        matches = (info.get('CFBundleIdentifier') == 'com.ldjx.accountmanager.migration-test'
                   and info.get('CFBundleVersion') == build and info.get('DiehaoGitSHA') == sha)
    except (OSError, ValueError, AttributeError, TypeError, ExpatError):
        print('UNVERIFIED: signed migration build metadata unavailable', file=sys.stderr)
        sys.exit(2)
    if not matches:
        sys.exit('FAIL: signed migration app identity or source build mismatch')
PY
python3 "$script_dir/compare-apple-app-identity.py" "$evidence/baseline.plist" "$evidence/candidate.plist" \
  --isolated-bundle com.ldjx.accountmanager.migration-test --formal-reference "$evidence/daily.plist"

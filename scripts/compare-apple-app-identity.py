"""Compare effective signing identity from two privately extracted entitlement plists."""

import argparse
import plistlib
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError


FORMAL_BUNDLE = "com.ldjx.accountmanager"


class IdentityEvidenceError(ValueError):
    pass


def identity(entitlements):
    if not isinstance(entitlements, dict):
        raise IdentityEvidenceError("Entitlements must be a plist dictionary")
    app = entitlements.get("application-identifier")
    team = entitlements.get("com.apple.developer.team-identifier")
    groups = entitlements.get("keychain-access-groups")
    if not isinstance(app, str) or app.partition(".")[2] != FORMAL_BUNDLE or not app.partition(".")[0]:
        raise IdentityEvidenceError("Missing or unexpected formal application identifier")
    if not isinstance(team, str) or not team:
        raise IdentityEvidenceError("Missing signing team entitlement")
    if not isinstance(groups, list) or not groups or not all(isinstance(group, str) and group for group in groups):
        raise IdentityEvidenceError("Effective Keychain access groups need independent confirmation")
    app_groups = entitlements.get("com.apple.security.application-groups", [])
    if not isinstance(app_groups, list) or not all(isinstance(group, str) and group for group in app_groups):
        raise IdentityEvidenceError("App Group entitlements need independent confirmation")
    return {"application identifier": app, "signing team": team, "Keychain access groups": frozenset(groups),
            "default Keychain access group": groups[0], "App Groups": frozenset(app_groups)}


def differences(baseline, candidate):
    baseline_identity = identity(baseline)
    candidate_identity = identity(candidate)
    return [field for field in baseline_identity if baseline_identity[field] != candidate_identity[field]]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path, help="Entitlements from the previously installed signing identity")
    parser.add_argument("candidate", type=Path, help="Entitlements from the signed candidate")
    args = parser.parse_args()
    try:
        with args.baseline.open("rb") as old, args.candidate.open("rb") as new:
            changed = differences(plistlib.load(old), plistlib.load(new))
    except IdentityEvidenceError as error:
        print(f"UNVERIFIED: {error}", file=sys.stderr)
        return 2
    except (OSError, plistlib.InvalidFileException, ValueError, ExpatError, TypeError, OverflowError):
        print("UNVERIFIED: cannot read the signed entitlement evidence", file=sys.stderr)
        return 2
    if changed:
        print(f"FAIL: {', '.join(changed)} changed")
        return 1
    print("PASS: formal application identifier, signing team, Keychain access and App Groups are consistent")
    return 0


if __name__ == "__main__":
    sys.exit(main())

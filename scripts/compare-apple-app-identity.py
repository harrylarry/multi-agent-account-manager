"""Compare effective signing identity from two privately extracted entitlement plists."""

import argparse
import plistlib
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError


FORMAL_BUNDLE = "com.ldjx.accountmanager"
ISOLATED_BUNDLES = (FORMAL_BUNDLE + ".migration-preview", FORMAL_BUNDLE + ".migration-test")


class IdentityEvidenceError(ValueError):
    pass


def concrete(value):
    return isinstance(value, str) and bool(value) and "*" not in value and not any(
        character.isspace() or ord(character) < 32 for character in value)


def identity(entitlements, bundle=FORMAL_BUNDLE):
    if not isinstance(entitlements, dict):
        raise IdentityEvidenceError("Entitlements must be a plist dictionary")
    app = entitlements.get("application-identifier")
    team = entitlements.get("com.apple.developer.team-identifier")
    groups = entitlements.get("keychain-access-groups")
    if not concrete(app) or app.partition(".")[2] != bundle or not app.partition(".")[0]:
        raise IdentityEvidenceError("Missing or unexpected application identifier")
    if not concrete(team):
        raise IdentityEvidenceError("Missing signing team entitlement")
    if not isinstance(groups, list) or not groups or not all(map(concrete, groups)):
        raise IdentityEvidenceError("Effective Keychain access groups need independent confirmation")
    app_groups = entitlements.get("com.apple.security.application-groups", [])
    if not isinstance(app_groups, list) or not all(map(concrete, app_groups)):
        raise IdentityEvidenceError("App Group entitlements need independent confirmation")
    return {"application identifier": app, "signing team": team, "Keychain access groups": frozenset(groups),
            "default Keychain access group": groups[0], "App Groups": frozenset(app_groups)}


def effective_groups(signing):
    return signing["Keychain access groups"] | signing["App Groups"] | {signing["application identifier"]}


def load_identity(path, bundle=FORMAL_BUNDLE):
    with path.open("rb") as file:
        return identity(plistlib.load(file), bundle)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path, help="Entitlements from the previously installed signing identity")
    parser.add_argument("candidate", type=Path, help="Entitlements from the signed candidate")
    parser.add_argument("--isolated-bundle", choices=ISOLATED_BUNDLES)
    parser.add_argument("--formal-reference", type=Path, help="Entitlements from the daily signed app, for isolation checks")
    args = parser.parse_args()
    if bool(args.isolated_bundle) != bool(args.formal_reference):
        parser.error("--isolated-bundle and --formal-reference must be supplied together")
    try:
        bundle = args.isolated_bundle or FORMAL_BUNDLE
        baseline = load_identity(args.baseline, bundle)
        candidate = load_identity(args.candidate, bundle)
        changed = [field for field in baseline if baseline[field] != candidate[field]]
        if args.formal_reference:
            daily = load_identity(args.formal_reference)
            if (effective_groups(baseline) | effective_groups(candidate)) & effective_groups(daily):
                print("FAIL: test and daily installations share a Keychain or App Group namespace")
                return 1
    except IdentityEvidenceError as error:
        print(f"UNVERIFIED: {error}", file=sys.stderr)
        return 2
    except (OSError, plistlib.InvalidFileException, ValueError, ExpatError, TypeError, OverflowError):
        print("UNVERIFIED: cannot read the signed entitlement evidence", file=sys.stderr)
        return 2
    if changed:
        print(f"FAIL: {', '.join(changed)} changed")
        return 1
    if args.isolated_bundle:
        print("PASS: the two test signatures match and their declared access groups are isolated from the daily app")
    else:
        print("PASS: formal application identifier, signing team, Keychain access and App Groups are consistent")
    return 0


if __name__ == "__main__":
    sys.exit(main())

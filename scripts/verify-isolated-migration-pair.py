"""Verify the two unsigned migration IPAs and their original CI checksums."""

import argparse
import hashlib
import plistlib
import re
from pathlib import Path
from zipfile import BadZipFile, ZipFile


BUNDLE = "com.ldjx.accountmanager.migration-test"
APP = "Payload/DiehaoManager.app/"
BASELINE_SHA = "6fef3051b40df5934ef0653b440b4caa370f5a0e"


def verify_ipa(path, expected_sha, expected_build):
    checksum = path.with_name(path.name + ".sha256").read_text(encoding="ascii").strip()
    parsed = re.fullmatch(r"([a-f0-9]{64}) [ *](.+)", checksum)
    if not parsed or parsed[2] != path.name:
        raise ValueError("checksum must name exactly this IPA")
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != parsed[1]:
            raise ValueError("IPA checksum mismatch")
    with ZipFile(path) as archive:
        names = archive.namelist()
        plist = APP + "Info.plist"
        binary = APP + "DiehaoManager"
        if names.count(plist) != 1 or names.count(binary) != 1:
            raise ValueError("unexpected IPA app layout")
        if any(name.startswith(APP + "_CodeSignature/") or name == APP + "embedded.mobileprovision" for name in names):
            raise ValueError("expected an unsigned CI IPA")
        info = plistlib.loads(archive.read(plist))
    expected = {"CFBundleIdentifier": BUNDLE, "DiehaoGitSHA": expected_sha,
                "CFBundleVersion": expected_build}
    if any(info.get(key) != value for key, value in expected.items()):
        raise ValueError("IPA identity, source SHA or build number mismatch")
    catalog = info.get("DiehaoTestCatalogVersion")
    if expected_build == "3" and (type(catalog) is not int or catalog <= 0):
        raise ValueError("candidate acceptance catalog is missing")
    return parsed[1], catalog


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--candidate-sha", required=True)
    args = parser.parse_args()
    if not re.fullmatch(r"[a-f0-9]{64}|[a-f0-9]{40}", args.candidate_sha) or args.candidate_sha == BASELINE_SHA:
        parser.error("candidate must use a different full Git SHA")
    for label, path, sha, build in (("baseline", args.baseline, BASELINE_SHA, "2"),
                                    ("candidate", args.candidate, args.candidate_sha, "3")):
        try:
            digest, catalog = verify_ipa(path, sha, build)
        except (BadZipFile, ValueError, OSError) as error:
            parser.exit(1, f"{label}: {error}\n")
        print(f"{label} {sha} build {build} catalog {catalog or 'absent'} sha256 {digest}")


if __name__ == "__main__":
    main()

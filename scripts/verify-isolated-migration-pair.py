"""Verify the two unsigned migration IPAs and their original CI checksums."""

import argparse
import hashlib
import plistlib
import re
import struct
from pathlib import Path
from zipfile import BadZipFile, ZipFile


BUNDLE = "com.ldjx.accountmanager.migration-test"
APP = "Payload/DiehaoManager.app/"
BASELINE_SHA = "6fef3051b40df5934ef0653b440b4caa370f5a0e"


def verify_unsigned_device_executable(binary):
    header = binary.read(32)
    if len(header) != 32:
        raise ValueError("truncated Mach-O header")
    magic, cpu, _, file_type, count, size, _, _ = struct.unpack("<8I", header)
    if (magic, cpu, file_type) != (0xFEEDFACF, 0x0100000C, 2):
        raise ValueError("expected a thin arm64 Mach-O executable")
    if not 0 < count <= size // 8 or size > 4 * 1024 * 1024:
        raise ValueError("invalid Mach-O load command range")
    commands = binary.read(size)
    if len(commands) != size:
        raise ValueError("truncated Mach-O load commands")
    offset = 0
    platforms = []
    for _ in range(count):
        if offset + 8 > size:
            raise ValueError("invalid Mach-O command layout")
        command, length = struct.unpack_from("<II", commands, offset)
        if length < 8 or length % 8 or offset + length > size:
            raise ValueError("invalid Mach-O command layout")
        if command == 0x1D:
            raise ValueError("expected Mach-O without LC_CODE_SIGNATURE")
        if command == 0x32:
            if length < 24:
                raise ValueError("invalid Mach-O platform command")
            platforms.append(struct.unpack_from("<I", commands, offset + 8)[0])
        offset += length
    if offset != size or platforms != [2]:
        raise ValueError("expected an iOS device executable")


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
        with archive.open(binary) as stream:
            verify_unsigned_device_executable(stream)
    expected = {"CFBundleIdentifier": BUNDLE, "DiehaoGitSHA": expected_sha,
                "CFBundleVersion": expected_build}
    if not isinstance(info, dict) or any(info.get(key) != value for key, value in expected.items()):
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

"""Prepare an isolated copy of the published unsigned Swift 0.2.1 IPA."""

import argparse
import hashlib
import plistlib
from copy import copy
from pathlib import Path
from zipfile import ZipFile


SOURCE_SHA256 = "7dc22802d037261f9be6039e0c5eb6910b355f24cbdda8160cdf7deb8e5115e6"
SOURCE_COMMIT = "6fef3051b40df5934ef0653b440b4caa370f5a0e"
APP = "Payload/DiehaoManager.app/"
PLIST = APP + "Info.plist"
EXECUTABLE = APP + "DiehaoManager"
OUTPUT = "diehao-migration-test-baseline-unsigned.ipa"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def build(source, directory):
    if digest(source) != SOURCE_SHA256:
        raise ValueError("published IPA checksum mismatch")
    target = directory / OUTPUT
    with ZipFile(source) as original:
        names = original.namelist()
        if len(set(names)) != len(names) or PLIST not in names or EXECUTABLE not in names:
            raise ValueError("unexpected published IPA layout")
        if any(name.startswith(APP + "_CodeSignature/") or name == APP + "embedded.mobileprovision" for name in names):
            raise ValueError("source IPA must be unsigned")
        info = plistlib.loads(original.read(PLIST))
        identity = (info.get("CFBundleIdentifier"), info.get("CFBundleVersion"), info.get("CFBundleExecutable"))
        if identity != ("com.ldjx.accountmanager", "2", "DiehaoManager"):
            raise ValueError("published IPA identity mismatch")
        if info.get("DiehaoGitSHA", SOURCE_COMMIT) != SOURCE_COMMIT:
            raise ValueError("published IPA source commit mismatch")
        info.update(CFBundleIdentifier="com.ldjx.accountmanager.migration-test",
                    CFBundleDisplayName="叠号隔离迁移", DiehaoGitSHA=SOURCE_COMMIT)
        with ZipFile(target, "x") as rewritten:
            for entry in original.infolist():
                data = plistlib.dumps(info, fmt=plistlib.FMT_BINARY) if entry.filename == PLIST else original.read(entry)
                rewritten.writestr(copy(entry), data)
        with ZipFile(target) as rewritten:
            if rewritten.namelist() != names or any(
                original.read(name) != rewritten.read(name) for name in names if name != PLIST
            ):
                raise ValueError("packaging changed content outside Info.plist")
            executable_digest = hashlib.sha256(rewritten.read(EXECUTABLE)).hexdigest()
    (directory / (OUTPUT + ".sha256")).write_text(f"{digest(target)}  {OUTPUT}\n", encoding="ascii")
    print(f"Published source SHA-256 {SOURCE_SHA256}\nUnchanged executable SHA-256 {executable_digest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("published_ipa", type=Path)
    parser.add_argument("output_directory", type=Path)
    args = parser.parse_args()
    build(args.published_ipa, args.output_directory)

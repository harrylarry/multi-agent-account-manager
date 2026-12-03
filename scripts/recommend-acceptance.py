"""Recommend acceptance cases from a Git commit range without running remote operations."""

import argparse
import fnmatch
import json
import subprocess
import sys


# Separate automatic fixture work from cases requiring authorization, hardware or independent observation.
RULES = (
    (("swift-host/AcceptanceLocalSafety.swift", "swift-host/ManagerCookieCodec.swift",
      "src-tauri/plugins/account-session/ios/Sources/AccountCookieTransfer.swift"),
     ("DH-COOKIE-TRANSFER-LOCAL-01",), ("DH-COOKIE-TRANSFER-01",)),
    (("swift-host/Acceptance*.swift", "swift-host/Diagnostic*.swift", "swift-host/project.yml",
      "scripts/parse-diagnostics.py", ".github/workflows/swift-host.yml"),
     ("DH-COOKIE-PREVIEW-01", "DH-COOKIE-PREVIEW-REJECTION-01", "DH-ENGINE-CLEANUP-01", "DH-ENGINE-QUARANTINE-01"),
     ("DH-ENGINE-SENTINEL-01", "DH-PLATFORM-DIAGNOSTICS-01")),
    (("swift-host/AcceptanceLocalSafety.swift", "swift-host/ManagerSendLedger.swift", "swift-host/ManagerSessions.swift", "swift-host/*AccountReader.swift",
      "swift-host/HarkReplyTracker.swift", "swift-host/Fingerprint*.swift", "swift-host/FingerprintResources/*"),
     ("DH-SEND-LEDGER-01", "DH-RECONCILE-MATCH-01"),
     ("DH-SEND-01", "DH-RECONCILE-01", "DH-FP-STREAM-01", "DH-FP-SCORE-01", "DH-HARK-PROOF-01")),
    (("swift-host/Muse*.swift", "swift-host/HarkAccountReader.swift", "swift-host/HarkReplyTracker.swift",
      "swift-host/ManagerSessionCache.swift", "swift-host/ManagerSessions.swift"), (),
     ("DH-MUSE-SUB-01", "DH-HARK-LIVE-01", "DH-HARK-OUTAGE-01", "DH-QUOTA-NATIVE-01", "DH-NOISE-01")),
    (("swift-host/ManagerProxy*.swift", "swift-host/ProxyAcceptance.swift", "swift-host/ManagerSessions.swift",
      "src-tauri/plugins/account-session/ios/Sources/AccountProxy.swift"), (),
     ("DH-PROXY-BINDING-01", "DH-PROXY-NATIVE-EXIT-01", "DH-PROXY-WEBVIEW-EXIT-01", "DH-PROXY-DNS-01",
      "DH-PROXY-FAIL-CLOSED-01")),
    (("swift-host/AcceptanceLocalSafety.swift", "swift-host/ManagerBackup*.swift", "swift-host/ManagerLanBackup*.swift", "swift-host/NativeBackupView.swift",
      "swift-host/ManagerAccountFile.swift", "swift-host/ManagerCredentials.swift", "swift-host/ManagerPlatform.swift",
      "swift-host/ManagerSendLedger.swift", "swift-host/App.swift"),
     ("DH-BACKUP-CODEC-01", "DH-BACKUP-RESTORE-LOCAL-01", "DH-ROOM-CLEANUP-LOCAL-01", "DH-SEND-LEDGER-01"),
     ("DH-BACKUP-01", "DH-SECRETS-01", "DH-ACCOUNT-ISOLATION-01", "DH-UPGRADE-01", "DH-ROOM-CLEANUP-01")),
)


def recommend(paths):
    automatic, gated, unmapped = set(), set(), set()
    for path in paths:
        matches = [rule for rule in RULES if any(fnmatch.fnmatchcase(path, pattern) for pattern in rule[0])]
        if not matches:
            unmapped.add(path)
        for _, local, manual in matches:
            automatic.update(local)
            gated.update(manual)
    return {"localFixtures": sorted(automatic), "gatedCases": sorted(gated), "unmappedPaths": sorted(unmapped)}


def changed_paths(base, head):
    revisions = [subprocess.check_output(["git", "rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}"],
                                         text=True).strip() for ref in (base, head)]
    raw = subprocess.check_output(["git", "diff", "--no-renames", "--name-only", "-z", *revisions, "--"])
    return raw.decode("utf-8", errors="surrogateescape").split("\0")[:-1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True)
    parser.add_argument("--head", default="HEAD")
    args = parser.parse_args()
    try:
        print(json.dumps(recommend(changed_paths(args.base, args.head)), indent=2))
    except subprocess.CalledProcessError:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

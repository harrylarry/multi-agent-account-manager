"""Recommend acceptance cases from a Git commit range without running remote operations."""

import argparse
import fnmatch
import json
import subprocess
import sys


# Separate automatic fixture work from cases requiring authorization, hardware or independent observation.
RULES = (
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
     ("DH-MUSE-SUB-01", "DH-HARK-LIST-01", "DH-HARK-UNREAD-01", "DH-HARK-REST-01", "DH-HARK-LIVE-01",
      "DH-HARK-OUTAGE-01", "DH-QUOTA-NATIVE-01", "DH-NOISE-01")),
    (("swift-host/ManagerProxy*.swift", "swift-host/ProxyAcceptance.swift", "swift-host/ManagerSessions.swift",
      "src-tauri/plugins/account-session/ios/Sources/AccountProxy.swift"), (),
     ("DH-PROXY-BINDING-01", "DH-PROXY-NATIVE-EXIT-01", "DH-PROXY-WEBVIEW-EXIT-01", "DH-PROXY-DNS-01")),
    (("swift-host/AcceptanceLocalSafety.swift", "swift-host/ManagerBackup*.swift", "swift-host/ManagerLanBackup*.swift", "swift-host/NativeBackupView.swift",
      "swift-host/ManagerAccountFile.swift", "swift-host/ManagerCredentials.swift", "swift-host/ManagerPlatform.swift",
      "swift-host/ManagerSendLedger.swift", "swift-host/App.swift"),
     ("DH-BACKUP-CODEC-01", "DH-SEND-LEDGER-01"),
     ("DH-BACKUP-01", "DH-SECRETS-01", "DH-ACCOUNT-ISOLATION-01", "DH-UPGRADE-01", "DH-ROOM-CLEANUP-01")),
    (("swift-host/AcceptanceLocalSafety.swift", "swift-host/ManagerAccountFile.swift", "swift-host/ManagerSnapshot.swift"),
     ("DH-ACCOUNT-ROUTING-01",), ("DH-SECRETS-01", "DH-ACCOUNT-ISOLATION-01", "DH-UPGRADE-01")),
    (("swift-host/ManagerCookieCodec.swift", "swift-host/ManagerCredentials.swift",
      "swift-host/ManagerCredentialsFixture.swift",
      "src-tauri/plugins/account-session/ios/Sources/AccountCookieTransfer.swift"),
     ("DH-COOKIE-PREVIEW-01", "DH-COOKIE-PREVIEW-REJECTION-01", "DH-BACKUP-CODEC-01"),
     ("DH-ACCOUNT-ISOLATION-01", "DH-COOKIE-TRANSFER-01", "DH-BACKUP-01")),
    (("swift-host/ManagerProxyPool.swift", "swift-host/ManagerCredentials.swift", "swift-host/NativeProxyView.swift"),
     (), ("DH-PROXY-SUB-01",)),
    (("src-tauri/plugins/account-session/ios/Sources/QuotaSyncRunner.swift",
      "src-tauri/plugins/account-session/ios/Sources/RecentAccountPages.swift"),
     (), ("DH-QUOTA-01", "DH-ACCOUNT-ISOLATION-01", "DH-PROXY-WEBVIEW-EXIT-01", "DH-PROXY-DNS-01")),
    (("swift-host/NativeManager.swift", "swift-host/ManagerAccountFile.swift",
      "src-tauri/plugins/account-session/ios/Sources/AccountTimeZone.swift"),
     (), ("DH-ACCOUNT-UI-01",)),
    (("swift-host/MuseApprovals.swift", "swift-host/ManagerApprovalAudit.swift",
      "swift-host/NativeApprovalView.swift", "swift-host/MuseAccountReader.swift",
      "swift-host/ManagerSessions.swift", "src-tauri/plugins/account-session/ios/Sources/ApprovalNotifications.swift",
      "src-tauri/plugins/account-session/ios/Sources/TaskWatcher.swift"),
     (), ("DH-APPROVAL-01", "DH-NOTIFY-01")),
    (("src-tauri/plugins/account-session/ios/Sources/AccountWebViewController.swift",),
     (), ("DH-ACCOUNT-ISOLATION-01", "DH-HARK-APPROVAL-01", "DH-PLATFORM-UI-01",
          "DH-PROXY-WEBVIEW-EXIT-01", "DH-PROXY-DNS-01")),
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


def resolve_commit(ref):
    return subprocess.check_output(["git", "rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}"],
                                   text=True).strip()


def changed_paths(base, head):
    raw = subprocess.check_output(["git", "diff", "--no-renames", "--name-only", "-z", base, head, "--"])
    return raw.decode("utf-8", errors="surrogateescape").split("\0")[:-1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    bases = parser.add_mutually_exclusive_group(required=True)
    bases.add_argument("--base", help="Compare directly against this commit")
    bases.add_argument("--pr-base", help="Record this target commit and compare against its merge base with the head")
    parser.add_argument("--head", default="HEAD")
    args = parser.parse_args()
    try:
        head = resolve_commit(args.head)
        requested_base = resolve_commit(args.pr_base or args.base)
        base = (subprocess.check_output(["git", "merge-base", requested_base, head], text=True).strip()
                if args.pr_base else requested_base)
        cases = recommend(changed_paths(base, head))
        report = {"schemaVersion": 1, "baseSHA": base, "headSHA": head, **cases}
        if args.pr_base:
            report["targetBaseSHA"] = requested_base
        print(json.dumps(report, indent=2))
    except subprocess.CalledProcessError:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

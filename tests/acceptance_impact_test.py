import json
import runpy
import subprocess
import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "recommend-acceptance.py"
RECOMMEND = runpy.run_path(str(SCRIPT))["recommend"]


class AcceptanceImpactTest(unittest.TestCase):
    def test_report_names_the_exact_compared_commits(self):
        command = [sys.executable, str(SCRIPT), "--base", "HEAD", "--head", "HEAD"]
        report = json.loads(subprocess.check_output(command, cwd=ROOT, text=True))
        head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        self.assertEqual(report, {"schemaVersion": 1, "baseSHA": head, "headSHA": head,
                                  "localFixtures": [], "gatedCases": [], "unmappedPaths": []})

    def test_ledger_change_includes_send_and_upgrade_without_auto_write(self):
        result = RECOMMEND(["swift-host/ManagerSendLedger.swift"])
        self.assertEqual(result["localFixtures"].count("DH-SEND-LEDGER-01"), 1)
        self.assertIn("DH-SEND-01", result["gatedCases"])
        self.assertIn("DH-UPGRADE-01", result["gatedCases"])
        self.assertNotIn("DH-SEND-01", result["localFixtures"])

    def test_pr_report_distinguishes_target_from_diff_base(self):
        command = [sys.executable, str(SCRIPT), "--pr-base", "HEAD", "--head", "HEAD^"]
        report = json.loads(subprocess.check_output(command, cwd=ROOT, text=True))
        head, target = [subprocess.check_output(["git", "rev-parse", ref], cwd=ROOT, text=True).strip()
                        for ref in ("HEAD^", "HEAD")]
        self.assertNotEqual(head, target)
        self.assertEqual(report, {"schemaVersion": 1, "baseSHA": head, "headSHA": head,
                                  "targetBaseSHA": target, "localFixtures": [], "gatedCases": [], "unmappedPaths": []})

    def test_proxy_evidence_remains_gated_and_unknown_paths_are_visible(self):
        result = RECOMMEND(["swift-host/ManagerProxyPool.swift", "swift-host/unmapped.swift"])
        self.assertEqual(result["localFixtures"], [])
        self.assertIn("DH-PROXY-DNS-01", result["gatedCases"])
        self.assertIn("DH-PROXY-SUB-01", result["gatedCases"])
        self.assertEqual(result["unmappedPaths"], ["swift-host/unmapped.swift"])

    def test_account_store_change_recommends_fixture_and_device_boundaries(self):
        result = RECOMMEND(["swift-host/ManagerAccountFile.swift"])
        self.assertIn("DH-ACCOUNT-ROUTING-01", result["localFixtures"])
        self.assertIn("DH-SECRETS-01", result["gatedCases"])
        self.assertIn("DH-UPGRADE-01", result["gatedCases"])
        self.assertIn("DH-ACCOUNT-UI-01", result["gatedCases"])

    def test_webkit_and_notification_changes_require_device_and_write_gates(self):
        result = RECOMMEND(["src-tauri/plugins/account-session/ios/Sources/AccountWebViewController.swift",
                            "src-tauri/plugins/account-session/ios/Sources/ApprovalNotifications.swift"])
        self.assertEqual(result["unmappedPaths"], [])
        self.assertEqual(result["localFixtures"], [])
        self.assertEqual(result["gatedCases"], ["DH-ACCOUNT-ISOLATION-01", "DH-APPROVAL-01",
                                               "DH-HARK-APPROVAL-01", "DH-NOTIFY-01", "DH-PLATFORM-UI-01",
                                               "DH-PROXY-DNS-01", "DH-PROXY-WEBVIEW-EXIT-01"])

    def test_background_quota_changes_require_device_egress_evidence(self):
        sources = "src-tauri/plugins/account-session/ios/Sources/"
        for filename in ("QuotaSyncRunner.swift", "RecentAccountPages.swift"):
            with self.subTest(filename=filename):
                result = RECOMMEND([sources + filename])
                self.assertEqual(result["unmappedPaths"], [])
                self.assertEqual(result["localFixtures"], [])
                self.assertEqual(result["gatedCases"], ["DH-ACCOUNT-ISOLATION-01", "DH-PROXY-DNS-01",
                                                       "DH-PROXY-WEBVIEW-EXIT-01", "DH-QUOTA-01"])

    def test_shared_cookie_transfer_changes_keep_device_evidence_gated(self):
        result = RECOMMEND(["src-tauri/plugins/account-session/ios/Sources/AccountCookieTransfer.swift"])
        self.assertEqual(result["unmappedPaths"], [])
        self.assertEqual(result["localFixtures"], ["DH-BACKUP-CODEC-01", "DH-COOKIE-PREVIEW-01",
                                                   "DH-COOKIE-PREVIEW-REJECTION-01"])
        self.assertEqual(result["gatedCases"], ["DH-ACCOUNT-ISOLATION-01", "DH-BACKUP-01", "DH-COOKIE-TRANSFER-01"])

    def test_approval_audit_alone_does_not_recommend_automatic_remote_actions(self):
        result = RECOMMEND(["swift-host/ManagerApprovalAudit.swift"])
        self.assertEqual(result["unmappedPaths"], [])
        self.assertEqual(result["localFixtures"], [])
        self.assertEqual(result["gatedCases"], ["DH-APPROVAL-01", "DH-NOTIFY-01"])


if __name__ == "__main__":
    unittest.main()

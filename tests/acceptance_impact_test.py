import runpy
import unittest
from pathlib import Path


RECOMMEND = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts" / "recommend-acceptance.py"))["recommend"]


class AcceptanceImpactTest(unittest.TestCase):
    def test_cookie_transfer_fixture_does_not_replace_device_regression(self):
        result = RECOMMEND(["src-tauri/plugins/account-session/ios/Sources/AccountCookieTransfer.swift"])
        self.assertEqual(result["localFixtures"], ["DH-COOKIE-TRANSFER-LOCAL-01"])
        self.assertEqual(result["gatedCases"], ["DH-COOKIE-TRANSFER-01"])
        self.assertEqual(result["unmappedPaths"], [])

    def test_ledger_change_includes_send_and_upgrade_without_auto_write(self):
        result = RECOMMEND(["swift-host/ManagerSendLedger.swift"])
        self.assertEqual(result["localFixtures"].count("DH-SEND-LEDGER-01"), 1)
        self.assertIn("DH-SEND-01", result["gatedCases"])
        self.assertIn("DH-UPGRADE-01", result["gatedCases"])
        self.assertNotIn("DH-SEND-01", result["localFixtures"])

    def test_proxy_evidence_remains_gated_and_unknown_paths_are_visible(self):
        result = RECOMMEND(["swift-host/ManagerProxyPool.swift", "swift-host/unmapped.swift"])
        self.assertEqual(result["localFixtures"], [])
        self.assertIn("DH-PROXY-DNS-01", result["gatedCases"])
        self.assertEqual(result["unmappedPaths"], ["swift-host/unmapped.swift"])


if __name__ == "__main__":
    unittest.main()

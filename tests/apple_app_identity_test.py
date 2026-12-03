import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "compare-apple-app-identity.py"


class AppleAppIdentityTest(unittest.TestCase):
    def setUp(self):
        self.old = {"application-identifier": "PRIVATE-PREFIX.com.ldjx.accountmanager",
                    "com.apple.developer.team-identifier": "PRIVATE-TEAM",
                    "keychain-access-groups": ["PRIVATE-SLOT-1", "PRIVATE-SLOT-2"]}

    def compare(self, new):
        with tempfile.TemporaryDirectory() as directory:
            baseline = Path(directory) / "old.plist"
            candidate = Path(directory) / "new.plist"
            baseline.write_bytes(plistlib.dumps(self.old))
            candidate.write_bytes(plistlib.dumps(new, fmt=plistlib.FMT_BINARY))
            result = subprocess.run([sys.executable, str(SCRIPT), str(baseline), str(candidate)],
                                    capture_output=True, text=True, check=False)
        self.assertNotIn("PRIVATE-", result.stdout + result.stderr)
        return result

    def test_matching_identity(self):
        self.assertEqual(self.compare(self.old).returncode, 0)

    def test_changed_default_group_is_rejected(self):
        result = self.compare(dict(self.old, **{"keychain-access-groups": ["PRIVATE-SLOT-2", "PRIVATE-SLOT-1"]}))
        self.assertEqual(result.returncode, 1)
        self.assertIn("default Keychain access group changed", result.stdout)

    def test_different_team_and_groups_are_rejected(self):
        result = self.compare(dict(self.old, **{"com.apple.developer.team-identifier": "PRIVATE-OTHER",
                                              "keychain-access-groups": ["PRIVATE-SLOT-2"]}))
        self.assertEqual(result.returncode, 1)
        self.assertIn("signing team, Keychain access groups, default Keychain access group changed", result.stdout)

    def test_changed_app_group_is_rejected(self):
        result = self.compare(dict(self.old, **{"com.apple.security.application-groups": ["PRIVATE-APP-GROUP"]}))
        self.assertEqual(result.returncode, 1)
        self.assertIn("App Groups changed", result.stdout)

    def test_preview_identifier_or_missing_groups_remain_unverified(self):
        result = self.compare(dict(self.old, **{"application-identifier": "PRIVATE-PREFIX.com.ldjx.accountmanager.migration-preview"}))
        self.assertEqual(result.returncode, 2)
        candidate = self.old.copy()
        candidate.pop("keychain-access-groups")
        self.assertEqual(self.compare(candidate).returncode, 2)

    def test_wildcard_and_malformed_namespaces_cannot_prove_identity(self):
        for key, value in (
            ("application-identifier", "*.com.ldjx.accountmanager"),
            ("keychain-access-groups", ["PRIVATE-PREFIX.*"]),
            ("com.apple.security.application-groups", ["PRIVATE-PREFIX.*"]),
            ("keychain-access-groups", ["PRIVATE-SLOT-1 "]),
        ):
            with self.subTest(key=key):
                result = self.compare(dict(self.old, **{key: value}))
                self.assertEqual(result.returncode, 2)
                self.assertIn("UNVERIFIED", result.stderr)

    def test_isolated_upgrade_rejects_any_shared_group_with_the_daily_app(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            formal, old, new = (root / name for name in ("formal.plist", "old.plist", "new.plist"))
            formal.write_bytes(plistlib.dumps(self.old))
            bundle = "com.ldjx.accountmanager.migration-test"
            isolated = dict(self.old, **{"application-identifier": "PRIVATE-PREFIX." + bundle,
                                         "keychain-access-groups": ["PRIVATE-ISOLATED"]})
            old.write_bytes(plistlib.dumps(isolated))
            command = [sys.executable, str(SCRIPT), str(old), str(new), "--isolated-bundle", bundle,
                       "--formal-reference", str(formal)]
            for overlap, code in ((False, 0), (True, 1)):
                candidate = dict(isolated, **{"com.apple.security.application-groups": ["PRIVATE-SLOT-1"] if overlap else []})
                new.write_bytes(plistlib.dumps(candidate))
                result = subprocess.run(command, capture_output=True, text=True, check=False)
                self.assertEqual(result.returncode, code, result.stderr)
                self.assertNotIn("PRIVATE-", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()

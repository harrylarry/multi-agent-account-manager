import json
import subprocess
import sys
import tempfile
import unittest
import uuid
import zipfile
from pathlib import Path

PARSER = Path(__file__).resolve().parents[1] / "scripts" / "parse-diagnostics.py"
SHA = "ac" * 20


class DiagnosticParserTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.archive = Path(directory.name) / "fixture.zip"
        build = {"version": "0.2.1", "number": "2", "gitSHA": SHA, "bundleID": "com.ldjx.test",
                 "testCatalogVersion": 1}
        self.manifest = {"schemaVersion": 1, "reportID": str(uuid.uuid4()), "exportedAt": 1234,
                         "build": build, "deviceModel": "Fixture", "systemVersion": "26.3",
                         "executionEnvironment": "simulator", "scope": {"from": 0, "through": 1234,
                             "latestFailure": False}, "missingEvidence": ["networkMetrics"]}
        self.events = []
        process = str(uuid.uuid4())
        for outcome in ("succeeded", "failed"):
            trace = str(uuid.uuid4())
            steps = [("previewTapped", "observed"), ("readInput", "started"), ("readInput", "succeeded"),
                     ("decodeInput", "started"), ("decodeInput", "succeeded"), ("validateInput", "started"),
                     ("validateInput", outcome)]
            for stage, kind in steps:
                event = {"timestamp": 1000, "processID": process, "traceID": trace, "build": build.copy(),
                         "feature": "DH-COOKIE", "stage": stage, "kind": kind}
                if kind == "failed":
                    event["code"] = "domainOutsideProvider"
                self.events.append(event)

    def write_zip(self, extra=None, run=None):
        self.manifest["eventCount"] = len(self.events)
        with zipfile.ZipFile(self.archive, "w") as report:
            report.writestr("manifest.json", json.dumps(self.manifest))
            report.writestr("summary.md", "PRIVATE MARKER")
            report.writestr("events.jsonl", "\n".join(map(json.dumps, self.events)))
            if run is not None:
                report.writestr("test-results.json", json.dumps(run))
            if extra:
                report.writestr(extra, "")

    def parse(self, *flags):
        return subprocess.run([sys.executable, "-X", "utf8", str(PARSER), str(self.archive), *flags],
                              capture_output=True, text=True, encoding="utf-8")

    def test_links_success_with_precise_rejection_and_omits_summary_text(self):
        self.write_zip()
        result = self.parse("--require-sha", SHA, "--expect-cookie-preview")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("last successful stage: decodeInput", result.stdout)
        self.assertIn("validateInput/domainOutsideProvider", result.stdout)
        self.assertNotIn("PRIVATE MARKER", result.stdout)

    def test_partial_trace_reports_gap(self):
        self.events.pop()
        self.write_zip()
        self.assertIn("missing terminal evidence", self.parse().stdout)
        self.assertNotEqual(self.parse("--expect-cookie-preview").returncode, 0)

    def test_notification_schedule_distinguishes_rejection_and_foreground_suppression(self):
        event = dict(self.events[-2], traceID=str(uuid.uuid4()), feature="DH-NOTIFY", stage="notificationSchedule")
        suppressed = dict(event, traceID=str(uuid.uuid4()))
        self.events.extend([event, dict(event, kind="failed", code="notificationScheduleRejected"),
                            dict(suppressed, stage="notificationSuppressedInForeground", kind="observed")])
        self.write_zip()
        result = self.parse("--require-sha", SHA, "--expect-cookie-preview")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("notificationSchedule/notificationScheduleRejected", result.stdout)
        self.assertIn("observed notificationSuppressedInForeground", result.stdout)
        self.assertNotIn("missing terminal evidence", result.stdout)

    def test_notification_approval_separates_preflight_rejection_from_unconfirmed_receipt(self):
        codes = ("notificationActionInvalid", "notificationActionExpired", "notificationDecisionUnconfirmed")
        template = self.events[0]
        self.events = [
            dict(template, feature="DH-NOTIFY", traceID=str(uuid.uuid4()), stage="notificationApprovalDecision",
                 kind="failed", code=code) for code in codes
        ]
        self.write_zip()
        parsed = self.parse()
        self.assertEqual(parsed.returncode, 0, parsed.stderr)
        for code in codes:
            self.assertIn(f"notificationApprovalDecision/{code}", parsed.stdout)
        self.assertIn("root cause: UNVERIFIED", parsed.stdout)

    def test_fingerprint_source_is_reported_without_sample_text(self):
        entry = self.events[0]
        for stage in ("fingerprintLiveTerminal", "fingerprintHistoryTerminal", "fingerprintSampleUnavailable"):
            self.events.append(dict(entry, traceID=str(uuid.uuid4()), feature="DH-FP-STREAM", stage=stage))
        self.write_zip()
        result = self.parse("--require-sha", SHA, "--expect-cookie-preview")
        self.assertEqual(result.returncode, 0, result.stderr)
        for stage in ("fingerprintLiveTerminal", "fingerprintHistoryTerminal", "fingerprintSampleUnavailable"):
            self.assertIn(f"observed {stage}", result.stdout)
        self.events[-1]["sampleText"] = "PRIVATE MARKER"
        self.write_zip()
        result = self.parse()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("PRIVATE MARKER", result.stderr)
    def test_backup_trace_keeps_committed_write_distinct_from_failed_readback(self):
        base = dict(self.events[0], feature="DH-BACKUP")
        self.manifest["scope"]["feature"] = "DH-BACKUP"
        self.events = [dict(base, stage=stage, kind=kind) for stage, kind in (
            ("backupRestoreDecode", "succeeded"), ("backupRestorePlan", "succeeded"),
            ("backupRestoreCommit", "started"), ("backupRestoreCommit", "succeeded"),
            ("backupRestoreReadback", "started"), ("backupRestoreReadback", "failed"),
        )]
        self.events[-1]["code"] = "backupOperationFailed"
        self.write_zip()
        result = self.parse("--require-sha", SHA)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("last successful stage: backupRestoreCommit", result.stdout)
        self.assertIn("backupRestoreReadback/backupOperationFailed", result.stdout)
        self.assertNotIn("PRIVATE MARKER", result.stdout)

    def test_backup_trace_reports_unverified_cleanup_after_restore_failure(self):
        base = dict(self.events[0], feature="DH-BACKUP")
        self.events = [
            dict(base, stage="backupRestoreCredentials", kind="failed", code="backupOperationFailed"),
            dict(base, stage="backupRestoreRollback", kind="failed", code="backupRollbackUnverified"),
        ]
        self.write_zip()
        result = self.parse()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("backupRestoreCredentials/backupOperationFailed", result.stdout)
        self.assertIn("backup restore cleanup: UNVERIFIED (backupRollbackUnverified)", result.stdout)

    def test_proxy_subscription_failure_is_parsed_alongside_cookie_events(self):
        self.events.append(dict(self.events[-1], traceID=str(uuid.uuid4()), feature="DH-PROXY-SUB",
                                stage="proxySubscriptionRefresh", code="operationFailed"))
        self.write_zip()
        result = self.parse("--require-sha", SHA, "--expect-cookie-preview")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("proxySubscriptionRefresh/operationFailed", result.stdout)

    def test_refuses_extra_file_fields_and_mismatched_build(self):
        self.write_zip("../outside.txt")
        self.assertNotEqual(self.parse().returncode, 0)
        self.events[0]["cookie"] = "PRIVATE MARKER"
        self.write_zip()
        result = self.parse()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("PRIVATE MARKER", result.stderr)
        del self.events[0]["cookie"]
        self.events[0]["build"]["gitSHA"] = "cd" * 20
        self.write_zip()
        self.assertNotEqual(self.parse("--require-sha", SHA).returncode, 0)

    def test_acceptance_reports_require_linked_verdicts(self):
        run_id = str(uuid.uuid4())
        event = self.events[0]
        event.update(runID=run_id, testID="DH-COOKIE-PREVIEW-01")
        self.events = [event]
        self.manifest["schemaVersion"] = 2
        result = {"testID": event["testID"], "traceID": event["traceID"], "feature": "DH-COOKIE",
                  "issue": 54, "version": 1, "kind": "local", "outcome": "FAIL", "reason": "timeout",
                  "startedAt": 1000, "finishedAt": 1100, "blockingTests": [], "cleanupFailed": False}
        run = {"id": run_id, "schemaVersion": 1, "build": self.manifest["build"],
               "startedAt": 999, "finishedAt": 1100, "results": [result]}
        self.write_zip(run=run)
        completed = self.parse("--require-sha", SHA)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertIn("FAIL (timeout)", completed.stdout)
        event["runID"] = str(uuid.uuid4())
        self.write_zip(run=run)
        self.assertNotEqual(self.parse().returncode, 0)


if __name__ == "__main__":
    unittest.main()

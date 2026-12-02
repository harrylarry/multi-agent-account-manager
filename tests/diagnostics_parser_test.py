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

    def write_zip(self, extra=None):
        self.manifest["eventCount"] = len(self.events)
        with zipfile.ZipFile(self.archive, "w") as report:
            report.writestr("manifest.json", json.dumps(self.manifest))
            report.writestr("summary.md", "PRIVATE MARKER")
            report.writestr("events.jsonl", "\n".join(map(json.dumps, self.events)))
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


if __name__ == "__main__":
    unittest.main()

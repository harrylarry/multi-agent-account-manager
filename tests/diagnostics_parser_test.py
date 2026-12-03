import json
import re
import runpy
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

    def write_zip(self, extra=None, run=None, protocol=None, metrics=None, state=None):
        self.manifest["eventCount"] = len(self.events)
        with zipfile.ZipFile(self.archive, "w") as report:
            report.writestr("manifest.json", json.dumps(self.manifest))
            report.writestr("summary.md", "PRIVATE MARKER")
            report.writestr("events.jsonl", "\n".join(map(json.dumps, self.events)))
            if run is not None:
                report.writestr("test-results.json", json.dumps(run))
            if protocol is not None:
                report.writestr("protocol-events.jsonl", "\n".join(map(json.dumps, protocol)))
            if metrics is not None:
                report.writestr("network-metrics.jsonl", "\n".join(map(json.dumps, metrics)))
            if state is not None:
                report.writestr("state-snapshot.json", json.dumps(state))
            if extra:
                report.writestr(extra, "")

    def parse(self, *flags):
        return subprocess.run([sys.executable, "-X", "utf8", str(PARSER), str(self.archive), *flags],
                              capture_output=True, text=True, encoding="utf-8")

    def test_parser_allows_every_emitted_stage_kind_and_code(self):
        recorder = PARSER.parents[1] / "swift-host" / "DiagnosticRecorder.swift"
        source = recorder.read_text(encoding="utf-8")
        parser = runpy.run_path(str(PARSER))
        for swift_enum, allowlist in (("DiagnosticStage", "STAGES"), ("DiagnosticKind", "KINDS"),
                                      ("DiagnosticCode", "CODES")):
            with self.subTest(swift_enum=swift_enum):
                declarations = source.split(f"enum {swift_enum}:", 1)[1].split("\n    var ", 1)[0].split("\n}", 1)[0]
                cases = re.findall(r"^    case ([^\n]+)", declarations, re.MULTILINE)
                names = {name.strip() for line in cases for name in line.split(",")}
                self.assertEqual(names.difference(parser[allowlist]), set())

    def test_links_success_with_precise_rejection_and_omits_summary_text(self):
        self.write_zip()
        result = self.parse("--require-sha", SHA, "--require-catalog", "1", "--expect-cookie-preview")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("last successful stage: decodeInput", result.stdout)
        self.assertIn("validateInput/domainOutsideProvider", result.stdout)
        self.assertNotIn("PRIVATE MARKER", result.stdout)
        self.assertNotIn("failure key", result.stdout)
        self.events[0]["build"]["testCatalogVersion"] = 2
        self.write_zip()
        self.assertIn("Test catalog version mismatch", self.parse("--require-catalog", "1").stderr)

    def test_partial_trace_reports_gap(self):
        self.events.pop()
        self.write_zip()
        self.assertIn("missing terminal evidence", self.parse().stdout)
        self.assertNotEqual(self.parse("--expect-cookie-preview").returncode, 0)

    def test_cookie_fixture_readback_is_not_misclassified_as_a_preview(self):
        template = self.events[0]
        self.events = [dict(template, stage=stage, kind="succeeded") for stage in (
            "cookieFixtureWrite", "cookieFixtureScopeRejection", "cookieFixtureRollback", "cookieFixtureReadback",
            "cookieFixtureIsolation"
        )]
        self.write_zip()
        result = self.parse()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("last successful stage: cookieFixtureIsolation", result.stdout)
        self.assertNotIn("preview tap", result.stdout)

    def test_gateway_substage_takes_precedence_over_parent_failure(self):
        template = self.events[0]
        self.events = [dict(template, feature="DH-NOISE", stage=stage, kind=kind, **details)
                       for stage, kind, details in (
                           ("noiseHandshake", "started", {}), ("noiseClientHello", "succeeded", {}),
                           ("noiseServerHello", "failed", {"code": "requestTimedOut"}),
                           ("noiseHandshake", "failed", {"code": "requestTimedOut"}))]
        self.write_zip()
        result = self.parse("--require-sha", SHA)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("first observed failure: DH-NOISE/noiseServerHello/requestTimedOut", result.stdout)

    def test_later_observation_and_retry_keep_earlier_evidence_and_open_stages(self):
        event = dict(self.events[0], feature="DH-PLATFORM", traceID=str(uuid.uuid4()))
        self.events = [dict(event, kind="observed", stage="crashDelivery", observedCount=2),
                       dict(event, kind="started", stage="readAccountSnapshot"),
                       dict(event, kind="started", stage="readAccountSnapshot"),
                       dict(event, kind="succeeded", stage="readAccountSnapshot"),
                       dict(event, kind="observed", stage="background")]
        self.write_zip()
        result = self.parse("--require-sha", SHA)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("observed crashDelivery · aggregate 2", result.stdout)
        self.assertIn("observed background", result.stdout)
        self.assertIn("missing terminal evidence: readAccountSnapshot", result.stdout)
        self.assertNotIn("preview tap", result.stdout)

    def test_proxy_binding_reason_codes_are_allowed_and_rendered(self):
        codes = ("proxyAccountStoreUnreadable", "proxyAccountUnavailable", "proxyBindingMissing", "proxyBindingDisabled",
                 "proxyBindingInvalid", "proxyProtocolMismatch", "proxyCredentialUnavailable", "proxyConfigurationUnsupported")
        template = self.events[0]
        self.events = [dict(template, traceID=str(uuid.uuid4()), feature="DH-PROXY-DNS", stage="proxyBinding",
                            kind="failed", code=code) for code in codes]
        self.write_zip()
        result = self.parse("--require-sha", SHA)
        self.assertEqual(result.returncode, 0, result.stderr)
        for code in codes:
            self.assertIn(f"proxyBinding/{code}", result.stdout)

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
            ("backupRestoreDecode", "succeeded"), ("backupRestoreStalePreview", "succeeded"),
            ("backupRestorePlan", "succeeded"),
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

    def test_send_acknowledgement_does_not_imply_a_complete_reply_or_known_root_cause(self):
        event = dict(self.events[0], traceID=str(uuid.uuid4()), feature="DH-SEND-LEDGER")
        self.events = [dict(event, stage=stage, kind=kind, **details) for stage, kind, details in (
            ("sendLedgerStart", "succeeded", {}),
            ("sendOutcome", "started", {}),
            ("sendAcknowledgement", "observed", {}),
            ("sendOutcome", "failed", {"code": "sendOutcomeUncertain"}),
            ("sendLedgerFinalize", "succeeded", {}),
        )]
        self.write_zip()
        report = self.parse()
        self.assertEqual(report.returncode, 0, report.stderr)
        self.assertIn("last successful stage: sendLedgerStart", report.stdout)
        self.assertIn("observed sendAcknowledgement", report.stdout)
        self.assertNotIn("sendCompleteReply", report.stdout)
        failure, = json.loads(self.parse("--triage-json").stdout)["failures"]
        self.assertEqual(failure["fingerprint"], "DH-SEND-LEDGER/sendOutcome/sendOutcomeUncertain")
        self.assertEqual(failure["rootCause"], "UNVERIFIED")
        self.assertEqual(failure["relatedIssues"], [43])

    def test_protocol_file_is_an_exact_projection_of_the_redacted_journal(self):
        self.manifest["schemaVersion"] = 3
        protocol_event = dict(self.events[0], feature="DH-NOISE", stage="noiseServerHello", kind="succeeded")
        self.events.append(protocol_event)
        self.write_zip(protocol=[protocol_event])
        result = self.parse("--triage-json", "--require-sha", SHA)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["protocolEventCount"], 1)
        for bad_projection in ([], self.events, [dict(protocol_event, payload="private fixture")]):
            self.write_zip(protocol=bad_projection)
            invalid = self.parse()
            self.assertEqual(invalid.stdout, "")
            self.assertIn("Protocol events do not match", invalid.stderr)
        self.events.pop()
        self.write_zip(protocol=[])
        self.assertIn("Protocol events evidence gap mismatch", self.parse().stderr)
        self.manifest["missingEvidence"].append("protocolEvents")
        self.write_zip(protocol=[])
        self.assertIn("Protocol events: 0", self.parse().stdout)

    def test_network_metrics_require_bounded_timings_and_the_exact_redacted_projection(self):
        self.manifest.update(schemaVersion=5, missingEvidence=["protocolEvents"])
        metric = dict(self.events[0], traceID=str(uuid.uuid4()), feature="DH-NETWORK",
                      stage="networkTLS", kind="observed", elapsedMilliseconds=27)
        self.events = [metric]
        self.write_zip(protocol=[], metrics=[metric])
        self.assertIn("observed networkTLS · 27 ms", self.parse().stdout)
        self.assertEqual(json.loads(self.parse("--triage-json").stdout)["networkMetricCount"], 1)
        self.write_zip(protocol=[], metrics=[dict(metric, url="private fixture")])
        rejected = self.parse()
        self.assertEqual(rejected.stdout, "")
        self.assertIn("Network metrics do not match", rejected.stderr)
        metric["elapsedMilliseconds"] = 3_600_001
        self.write_zip(protocol=[], metrics=[metric])
        self.assertIn("Invalid network timing observation", self.parse().stderr)

    def test_export_time_state_contains_only_consistent_aggregate_counts(self):
        self.manifest.update(schemaVersion=7, missingEvidence=["protocolEvents", "networkMetrics"])
        counts = {"muse": 2, "hark": 1, "authenticated": 1, "configuredProxy": 2, "cleanupReservations": 1}
        state = {"capturedAt": 1230, "accounts": counts, "unresolvedSends": 1}
        self.write_zip(protocol=[], metrics=[], state=state)
        report = self.parse("--triage-json")
        self.assertEqual(report.returncode, 0, report.stderr)
        self.assertEqual(json.loads(report.stdout)["businessStateAtExport"], state)
        self.assertIn("Unresolved sends at export: 1", self.parse().stdout)
        for invalid in (dict(counts, authenticated=4), dict(counts, proxyPassword="PRIVATE MARKER")):
            self.write_zip(protocol=[], metrics=[], state=dict(state, accounts=invalid))
            rejected = self.parse()
            self.assertNotEqual(rejected.returncode, 0)
            self.assertEqual(rejected.stdout, "")
            self.assertNotIn("PRIVATE MARKER", rejected.stderr)
        self.write_zip(protocol=[], metrics=[], state=dict(state, unresolvedSends=True))
        self.assertNotEqual(self.parse().returncode, 0)
        self.write_zip(protocol=[], metrics=[], state={"capturedAt": 1230})
        self.assertIn("Business state evidence gap mismatch", self.parse().stderr)
        self.manifest["missingEvidence"].append("businessState")
        self.write_zip(protocol=[], metrics=[], state={"capturedAt": 1230})
        self.assertEqual(self.parse().returncode, 0)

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
        failures = json.loads(self.parse("--triage-json").stdout)["failures"]
        notification = next(failure for failure in failures if failure["fingerprint"].startswith("DH-NOTIFY/"))
        self.assertEqual(notification["relatedIssues"], [52])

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
        self.assertIn("failure key: DH-COOKIE-PREVIEW-01/v1/timeout · Issue #54", completed.stdout)
        dependent = dict(result, testID="DH-DEPENDENT-01", traceID=str(uuid.uuid4()),
                         outcome="BLOCKED", reason="dependency", blockingTests=[event["testID"]])
        remote_write = dict(dependent, testID="DH-WRITE-01", traceID=str(uuid.uuid4()), kind="sideEffect")
        run["results"].extend((dependent, remote_write))
        self.write_zip(run=run)
        machine = self.parse("--triage-json")
        self.assertEqual(machine.returncode, 0, machine.stderr)
        output = json.loads(machine.stdout)
        self.assertEqual(output["retestCandidates"], [event["testID"], dependent["testID"]])
        self.assertIsNone(output["recordedAuthorizedTests"])
        self.assertEqual(output["results"][0]["failureKey"], "DH-COOKIE-PREVIEW-01/v1/timeout")
        self.assertIsNone(output["results"][0]["fingerprint"])
        self.assertEqual(output["results"][-1]["kind"], "sideEffect")
        self.assertEqual(output["results"][0]["eventEvidenceGaps"], ["acceptanceStart", "acceptanceVerdict"])
        event.update(stage="validateInput", kind="failed", code="domainOutsideProvider")
        result.update(outcome="PASS")
        result.pop("reason")
        self.write_zip(run=run)
        inconsistent = self.parse("--triage-json")
        self.assertNotEqual(inconsistent.returncode, 0)
        self.assertIn("Dependency blocker conflicts", inconsistent.stderr)
        self.assertEqual(inconsistent.stdout, "")
        run["results"] = [result, dict(dependent, reason="cleanup"), remote_write]
        remote_write.update(reason="authorization", blockingTests=[])
        self.write_zip(run=run)
        inconsistent = self.parse("--triage-json")
        self.assertNotEqual(inconsistent.returncode, 0)
        self.assertIn("Cleanup blocker conflicts", inconsistent.stderr)
        run["results"][1]["blockingTests"] = []
        self.write_zip(run=run)
        machine = self.parse("--triage-json")
        self.assertEqual(machine.returncode, 0, machine.stderr)
        output = json.loads(machine.stdout)
        self.assertEqual(output["failures"][0]["acceptanceOutcomes"], {"PASS": 1})
        self.assertEqual(output["retestCandidates"], [])
        event["runID"] = str(uuid.uuid4())
        self.write_zip(run=run)
        self.assertNotEqual(self.parse().returncode, 0)

    def test_retest_recommendation_requires_every_recorded_blocker_to_be_retestable(self):
        self.manifest["schemaVersion"] = 2
        self.events = []
        case = {"feature": "DH-BACKUP", "issue": 41, "version": 1, "kind": "local",
                "outcome": "FAIL", "reason": "assertion", "startedAt": 1000, "finishedAt": 1100,
                "blockingTests": [], "cleanupFailed": False}
        local = dict(case, testID="DH-LOCAL-01", traceID=str(uuid.uuid4()))
        other = dict(case, testID="DH-LOCAL-02", traceID=str(uuid.uuid4()))
        write = dict(case, testID="DH-WRITE-01", traceID=str(uuid.uuid4()), kind="sideEffect")
        remote = dict(case, testID="DH-READ-01", traceID=str(uuid.uuid4()), kind="remoteRead",
                      outcome="BLOCKED", reason="dependency", finishedAt=1200)
        run = {"id": str(uuid.uuid4()), "schemaVersion": 1, "build": self.manifest["build"],
               "startedAt": 999, "finishedAt": 1200, "results": [local, other, write, remote]}
        remote["blockingTests"] = [local["testID"], write["testID"]]
        self.write_zip(run=run)
        mixed = self.parse("--triage-json")
        self.assertEqual(mixed.returncode, 0, mixed.stderr)
        self.assertEqual(json.loads(mixed.stdout)["retestCandidates"], [local["testID"], other["testID"]])

        remote["blockingTests"] = [local["testID"], other["testID"]]
        self.write_zip(run=run)
        eligible = self.parse("--triage-json")
        self.assertEqual(eligible.returncode, 0, eligible.stderr)
        self.assertEqual(json.loads(eligible.stdout)["retestCandidates"],
                         [local["testID"], other["testID"], remote["testID"]])

    def test_historical_triage_preserves_execution_build_and_catalog_without_events(self):
        self.manifest["schemaVersion"] = 2
        self.manifest["build"] = dict(self.manifest["build"], gitSHA="fe" * 20, testCatalogVersion=2)
        self.events = []
        run_build = dict(self.manifest["build"], gitSHA=SHA, testCatalogVersion=1)
        result = {"testID": "DH-LOCAL-01", "traceID": str(uuid.uuid4()), "feature": "DH-COOKIE",
                  "issue": 54, "version": 1, "kind": "local", "outcome": "PASS",
                  "startedAt": 1000, "finishedAt": 1100, "blockingTests": [], "cleanupFailed": False}
        run = {"id": str(uuid.uuid4()), "schemaVersion": 1, "build": run_build,
               "startedAt": 999, "finishedAt": 1100, "results": [result]}
        self.write_zip(run=run)

        parsed = self.parse("--triage-json")
        self.assertEqual(parsed.returncode, 0, parsed.stderr)
        output = json.loads(parsed.stdout)
        self.assertEqual((output["exportBuild"], output["exportCatalog"]), ("fe" * 20, 2))
        self.assertEqual((output["runBuild"], output["runCatalog"]), (SHA, 1))
        self.assertEqual(output["failures"], [])
        self.assertEqual(output["results"][0]["eventEvidenceGaps"], ["acceptanceStart", "acceptanceVerdict"])
        self.assertIn(f"Run build: {SHA} · catalog 1", self.parse().stdout)
        self.assertIn("Build SHA mismatch", self.parse("--require-sha", "fe" * 20).stderr)
        started = {"timestamp": 1000, "processID": str(uuid.uuid4()), "traceID": result["traceID"],
                   "build": run_build, "feature": "DH-DEVICE-ACCEPTANCE-INFRA", "stage": "acceptanceCase",
                   "kind": "started", "runID": run["id"], "testID": result["testID"]}
        self.events = [started, dict(started, timestamp=1100, kind="succeeded")]
        self.write_zip(run=run)
        self.assertEqual(json.loads(self.parse("--triage-json").stdout)["results"][0]["eventEvidenceGaps"], [])
        contract = ("--require-device-bundle", "com.ldjx.test", "--require-pass", result["testID"])
        self.assertIn("does not declare device execution", self.parse(*contract).stderr)
        self.manifest["executionEnvironment"] = "device"
        self.write_zip(run=run)
        self.assertEqual(self.parse(*contract).returncode, 0)
        wrong_bundle = self.parse("--require-device-bundle", "com.ldjx.formal", "--require-pass", result["testID"])
        self.assertNotEqual(wrong_bundle.returncode, 0)
        self.assertIn("Device bundle ID mismatch", wrong_bundle.stderr)
        self.events = [started]
        self.write_zip(run=run)
        self.assertIn("Missing linked PASS evidence", self.parse(*contract).stderr)
        self.events += [dict(started, timestamp=1100, kind="succeeded"),
                        dict(started, timestamp=1101, kind="failed", code="acceptanceFailed")]
        self.write_zip(run=run)
        self.assertIn("Missing linked PASS evidence", self.parse(*contract).stderr)

        result.update(outcome="UNVERIFIED", reason="interruption")
        self.events = [started]
        self.write_zip(run=run)
        self.assertEqual(json.loads(self.parse("--triage-json").stdout)["results"][0]["eventEvidenceGaps"], [])
        self.manifest["schemaVersion"] = 4
        self.manifest["missingEvidence"].append("protocolEvents")
        self.write_zip(run=run, protocol=[])
        json_report = json.loads(self.parse("--triage-json").stdout)
        self.assertEqual(json_report["protocolEventCount"], 0)
        self.assertEqual(json_report["runBuild"], SHA)
        self.manifest["schemaVersion"] = 6
        self.write_zip(run=run, protocol=[], metrics=[])
        self.assertEqual(json.loads(self.parse("--triage-json").stdout)["networkMetricCount"], 0)
        self.manifest["schemaVersion"] = 8
        self.manifest["missingEvidence"].append("businessState")
        self.write_zip(run=run, protocol=[], metrics=[], state={"capturedAt": 1200})
        self.assertEqual(json.loads(self.parse("--triage-json").stdout)["businessStateAtExport"], {"capturedAt": 1200})


    def test_batch_reports_missing_scenarios_and_rejects_run_id_mismatch(self):
        run_id = str(uuid.uuid4()).upper()
        batch_id = str(uuid.uuid4())
        event = self.events[0]
        event.update(runID=run_id, testID="DH-LOCAL")
        self.events = [event]
        self.manifest["schemaVersion"] = 2
        result = {"testID": event["testID"], "traceID": event["traceID"], "feature": "DH-COOKIE",
                  "issue": 54, "version": 1, "kind": "local", "outcome": "PASS",
                  "startedAt": 1000, "finishedAt": 1100, "blockingTests": [], "cleanupFailed": False}
        planned = ["localOnly", "providerSync", "engineInterruption"]
        run = {"id": run_id, "schemaVersion": 1, "build": self.manifest["build"],
               "startedAt": 999, "finishedAt": 1100, "results": [result],
               "batch": {"id": batch_id, "scenario": "localOnly", "planned": planned, "authorizedTests": []}}
        self.write_zip(run=run)
        payload = self.archive.read_bytes()
        for wrong_id in (False, True):
            index_id = str(uuid.uuid4()) if wrong_id else run_id
            index = {"schemaVersion": 1, "batchID": batch_id, "planned": planned, "runIDs": [index_id]}
            with zipfile.ZipFile(self.archive, "w") as archive:
                archive.writestr("batch.json", json.dumps(index))
                archive.writestr(f"run-{index_id}.zip", payload)
            result = self.parse("--require-sha", SHA)
            if wrong_id:
                self.assertNotEqual(result.returncode, 0)
            else:
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("Unrecorded scenarios: providerSync, engineInterruption", result.stdout)
                machine = self.parse("--require-sha", SHA, "--triage-json")
                self.assertEqual(machine.returncode, 0, machine.stderr)
                triage = json.loads(machine.stdout)
                self.assertEqual(triage["unrecordedScenarios"], planned[1:])
                self.assertEqual(triage["reports"][0]["scenario"], "localOnly")
                self.assertEqual(triage["reports"][0]["recordedAuthorizedTests"], [])
                self.assertEqual(triage["reports"][0]["results"][0]["reportedIssue"], 54)
                self.assertNotIn(run_id, machine.stdout)
                for flags in ((), ("--triage-json",)):
                    wrong_build = self.parse("--require-sha", "fe" * 20, *flags)
                    self.assertNotEqual(wrong_build.returncode, 0)
                    self.assertIn("Build SHA mismatch", wrong_build.stderr)
                    self.assertEqual(wrong_build.stdout, "")

    def test_batch_retest_requires_same_build_and_a_failed_local_source_case(self):
        source_id, retest_id, batch_id = (str(uuid.uuid4()) for _ in range(3))
        planned = ["engineIsolation", "engineRetest"]
        self.events = []
        self.manifest["schemaVersion"] = 2
        build = self.manifest["build"]

        def report(run_id, scenario, timestamp, sha=SHA, test_id="DH-LOCAL-01", kind="local"):
            result = {"testID": test_id, "traceID": str(uuid.uuid4()), "feature": "DH-COOKIE",
                      "issue": 52, "version": 1, "kind": kind,
                      "outcome": "FAIL" if run_id == source_id else "PASS",
                      "finishedAt": timestamp + 1, "blockingTests": [], "cleanupFailed": False}
            context = {"id": batch_id, "scenario": scenario, "planned": planned, "authorizedTests": []}
            if run_id != source_id:
                context["retestOf"] = source_id
            run = {"id": run_id, "schemaVersion": 1, "build": dict(build, gitSHA=sha),
                   "startedAt": timestamp, "finishedAt": timestamp + 1, "results": [result], "batch": context}
            self.write_zip(run=run)
            return self.archive.read_bytes()

        source = report(source_id, planned[0], 100)
        for options, expected in (
            ({}, None),
            ({"sha": "cd" * 20}, "Retest build differs"),
            ({"test_id": "DH-UNRELATED-01"}, "did not include a failed local source case"),
            ({"kind": "manual"}, "Invalid automatic retest"),
        ):
            with self.subTest(options=options):
                retest = report(retest_id, planned[1], 102, **options)
                index = {"schemaVersion": 1, "batchID": batch_id, "planned": planned, "runIDs": [source_id, retest_id]}
                with zipfile.ZipFile(self.archive, "w") as archive:
                    archive.writestr("batch.json", json.dumps(index))
                    archive.writestr(f"run-{source_id}.zip", source)
                    archive.writestr(f"run-{retest_id}.zip", retest)
                parsed = self.parse("--triage-json")
                if expected:
                    self.assertNotEqual(parsed.returncode, 0)
                    self.assertIn(expected, parsed.stderr)
                    self.assertEqual(parsed.stdout, "")
                else:
                    self.assertEqual(parsed.returncode, 0, parsed.stderr)
                    self.assertEqual(len(json.loads(parsed.stdout)["reports"]), 2)


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Validate a Diehao M1 ZIP and print per-trace evidence without extracting files."""

import argparse
import io
import json
import math
import re
import sys
import uuid
import zipfile
from pathlib import Path

FILES = {"manifest.json", "summary.md", "events.jsonl"}
PROTOCOL_FILE = "protocol-events.jsonl"
METRICS_FILE = "network-metrics.jsonl"
STATE_FILE = "state-snapshot.json"
NETWORK_STAGES = {"networkDNS", "networkConnect", "networkTLS", "networkRequest", "networkResponse"}
PROTOCOL_STAGES = {
    "noiseHandshake", "noiseClientHello", "noiseServerHello", "noiseClientFinish", "gatewayPing",
    "harkSSE", "harkPoll", "harkLiveEvent", "harkDedup", "harkReconnect", "harkListening",
    "harkCompletionSeen", "harkTransportInterrupted", "museSubscription", "museLiveEvent",
    "museListening", "museHistoryCompletion", "museHistorySameCompletion",
    "sendAcknowledgement", "sendCompleteReply",
}
STAGES = {
    **dict.fromkeys(NETWORK_STAGES, "DH-NETWORK"),
    **dict.fromkeys(("previewTapped", "readInput", "decodeInput", "validateInput", "cookieFixtureWrite",
                     "cookieFixtureReadback", "cookieFixtureScopeRejection", "cookieFixtureIsolation",
                     "cookieFixtureRollback"), "DH-COOKIE"),
    **dict.fromkeys(("backupPreviewDecode", "backupPreviewPlan", "backupRestoreDecode", "backupRestorePlan",
                     "backupRestoreCredentials", "backupRestoreCommit", "backupRestoreReadback",
                     "backupRestoreRollback", "backupRestoreStalePreview"), "DH-BACKUP"),
    **dict.fromkeys(("launch", "active", "background", "memoryWarning", "readAccountSnapshot",
                     "crashDelivery", "hangDelivery"), "DH-PLATFORM"),
    "acceptanceCase": "DH-DEVICE-ACCEPTANCE-INFRA",
    "acceptanceSentinel": "DH-DEVICE-ACCEPTANCE-INFRA",
    **dict.fromkeys(("accountRouting", "sessionCookies", "vmLease", "gatewayToken"), "DH-MUSE-AUTH"),
    **dict.fromkeys(("noiseHandshake", "noiseClientHello", "noiseServerHello", "noiseClientFinish", "gatewayPing"), "DH-NOISE"),
    **dict.fromkeys(("harkRouting", "harkCookies", "harkList", "harkUnread", "harkMain", "harkSSE", "harkPoll",
                     "harkLiveEvent", "harkDedup", "harkReconnect", "harkListening", "harkCompletionSeen",
                     "harkNetworkDown", "harkNetworkRestored", "harkTransportInterrupted"), "DH-HARK-REST"),
    **dict.fromkeys(("museHistory", "museUnreadRead", "museUnreadWrite", "museSubscription", "museLiveEvent",
                     "museListening", "museHistoryCompletion", "museHistorySameCompletion"), "DH-MUSE-SUB"),
    "quotaResponse": "DH-QUOTA",
    **dict.fromkeys(("proxyBinding", "proxyReachability", "proxyExit", "proxyWebExit",
                     "proxyConfigurationRejection"), "DH-PROXY-DNS"),
    "proxySubscriptionRefresh": "DH-PROXY-SUB",
    **dict.fromkeys(("notificationSchedule", "notificationSuppressedInForeground"), "DH-NOTIFY"),
    **dict.fromkeys(("fingerprintLiveTerminal", "fingerprintHistoryTerminal", "fingerprintSampleUnavailable"), "DH-FP-STREAM"),
    **dict.fromkeys(("sendPreflight", "sendLedgerPrepare", "sendTargetAllocation", "sendLedgerStart", "sendOutcome",
                     "sendAcknowledgement", "sendCompleteReply", "sendReconcile", "sendLedgerFinalize"), "DH-SEND-LEDGER"),
}
KINDS = {"observed", "started", "succeeded", "failed", "cancelled"}
CODES = {"inputRejected", "domainOutsideProvider", "snapshotUnavailable", "acceptanceFailed",
         "operationFailed", "observationRejected", "requestTimedOut", "transportUnavailable", "proxyAccountStoreUnreadable",
         "proxyAccountUnavailable", "proxyBindingMissing", "proxyBindingDisabled", "proxyBindingInvalid",
         "proxyProtocolMismatch", "proxyCredentialUnavailable", "proxyConfigurationUnsupported", "backupOperationFailed",
         "backupRollbackUnverified", "notificationScheduleRejected", "sendInputInvalid", "sendLedgerUnavailable",
         "sendReconcileRequired", "sendRouteChanged", "sendOutcomeUncertain"}
GAPS = {"automatedRun", "networkMetrics", "protocolEvents", "businessState",
        "installationSignature", "buildGitSHA", "matchingEvents", "incompleteRunEvents", "sendLedgerState"}
OUTCOMES = {"PASS", "FAIL", "BLOCKED", "SKIPPED", "CANCELLED", "NEEDS_MANUAL", "UNVERIFIED"}
REASONS = {"assertion", "dependency", "prerequisite", "authorization", "timeout", "cancellation",
           "interruption", "cleanup", "evidenceMissing"}
LIMIT = 1024 * 1024
SCENARIOS = ("localOnly", "proxyHTTP", "proxyHTTPS", "proxySOCKS5", "engineIsolation",
             "engineRetest", "engineCancellation", "engineInterruption", "providerSync")


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def fields(value, required, optional=()):
    require(isinstance(value, dict) and set(required) <= value.keys()
            and value.keys() <= set(required) | set(optional), "Unexpected or missing fields")


def identifier(value):
    require(isinstance(value, str) and re.fullmatch(
        r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", value), "Invalid identifier")
    return str(uuid.UUID(value))


def number(value):
    require(type(value) in (int, float) and math.isfinite(value), "Invalid timestamp")
    return value


def integer(value, minimum=0):
    require(type(value) is int and minimum <= value <= 2**53 - 1, "Invalid numeric field")
    return value


def matches(value, pattern):
    require(isinstance(value, str) and re.fullmatch(pattern, value), "Invalid build or device metadata")


def validate_build(build):
    fields(build, ("version", "number", "bundleID", "testCatalogVersion"), ("gitSHA",))
    matches(build["version"], r"(?:[0-9]+(?:\.[0-9]+){0,3}|unknown)")
    matches(build["number"], r"(?:[0-9]+(?:\.[0-9]+){0,3}|unknown)")
    matches(build["bundleID"], r"[A-Za-z0-9.-]{1,120}")
    integer(build["testCatalogVersion"], 1)
    if "gitSHA" in build:
        matches(build["gitSHA"], r"[0-9a-f]{40}")


def object_from_pairs(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs), "Duplicate JSON keys")
    return result


def decode(data):
    return json.loads(data, object_pairs_hook=object_from_pairs)


def load_report(path):
    size = path.stat().st_size if isinstance(path, Path) else path.getbuffer().nbytes
    require(size <= 2 * LIMIT, "ZIP exceeds the size limit")
    with zipfile.ZipFile(path) as archive:
        members = archive.infolist()
        names = {item.filename for item in members}
        require(len(members) == len(names)
                and FILES <= names <= FILES | {"test-results.json", PROTOCOL_FILE, METRICS_FILE, STATE_FILE},
                "Unexpected archive entries")
        require(sum(item.file_size for item in members) <= LIMIT, "Archive exceeds the uncompressed size limit")
        manifest = decode(archive.read("manifest.json"))
        results = decode(archive.read("test-results.json")) if "test-results.json" in names else None
        # Check the ZIP CRC for all files, and never display free-form archive text.
        archive.read("summary.md").decode("utf-8")
        event_lines = archive.read("events.jsonl").splitlines()
        events = [decode(line) for line in event_lines]
        protocol_lines = archive.read(PROTOCOL_FILE).splitlines() if PROTOCOL_FILE in names else None
        metric_lines = archive.read(METRICS_FILE).splitlines() if METRICS_FILE in names else None
        state = decode(archive.read(STATE_FILE)) if STATE_FILE in names else None
    fields(manifest, ("schemaVersion", "reportID", "exportedAt", "build", "deviceModel", "systemVersion",
                      "executionEnvironment", "scope", "eventCount", "missingEvidence"), ("persistenceIssue",))
    version = integer(manifest["schemaVersion"])
    require(1 <= version <= 8 and (version % 2 == 0) == ("test-results.json" in names)
            and (version >= 3) == (protocol_lines is not None) and (version >= 5) == (metric_lines is not None)
            and (version >= 7) == (STATE_FILE in names),
            "Unsupported schema version or archive entries")
    identifier(manifest["reportID"])
    number(manifest["exportedAt"])
    validate_build(manifest["build"])
    matches(manifest["deviceModel"], r"[A-Za-z0-9_,.-]{1,32}")
    matches(manifest["systemVersion"], r"[0-9]+(?:\.[0-9]+){0,3}")
    require(manifest["executionEnvironment"] in ("device", "simulator"), "Invalid execution environment")
    require(isinstance(manifest["missingEvidence"], list)
            and all(gap in GAPS for gap in manifest["missingEvidence"]), "Unknown evidence gap")
    if STATE_FILE in names:
        accounts = None
        if state is not None:
            fields(state, ("capturedAt",), ("accounts", "unresolvedSends"))
            number(state["capturedAt"])
            if "unresolvedSends" in state:
                require(integer(state["unresolvedSends"]) <= 100_000
                        and "sendLedgerState" not in manifest["missingEvidence"], "Invalid unresolved send evidence")
            if "accounts" in state:
                accounts = state["accounts"]
                fields(accounts, ("muse", "hark", "authenticated", "configuredProxy", "cleanupReservations"))
                require(all(integer(count) <= 100_000 for count in accounts.values()), "Invalid aggregate account count")
                total = accounts["muse"] + accounts["hark"]
                require(accounts["authenticated"] <= total and accounts["configuredProxy"] <= total,
                        "Aggregate account counts conflict")
        require(("businessState" in manifest["missingEvidence"]) == (accounts is None), "Business state evidence gap mismatch")
        manifest["businessStateAtExport"] = state
    extensions = (
        (protocol_lines, PROTOCOL_STAGES, "protocolEvents", "protocolEventCount", "Protocol events"),
        (metric_lines, NETWORK_STAGES, "networkMetrics", "networkMetricCount", "Network metrics"),
    )
    for lines, stages, gap, count, label in extensions:
        if lines is None:
            continue
        projection = [line for line, event in zip(event_lines, events)
                      if isinstance(event, dict) and event.get("stage") in stages]
        require(lines == projection, f"{label} do not match the redacted event journal")
        require((gap in manifest["missingEvidence"]) == (not lines), f"{label} evidence gap mismatch")
        manifest[count] = len(lines)
    require(manifest.get("persistenceIssue") in (None, "unavailable", "unreadable"), "Unknown journal warning")
    scope = manifest["scope"]
    fields(scope, ("from", "through", "latestFailure"), ("feature",))
    require(number(scope["from"]) <= number(scope["through"]) and type(scope["latestFailure"]) is bool
            and (scope.get("feature") is None or scope["feature"] in STAGES.values()), "Invalid report scope")
    require(integer(manifest["eventCount"]) == len(events) <= 512, "Event count mismatch")
    for event in events:
        fields(event, ("timestamp", "processID", "traceID", "build", "feature", "stage", "kind"),
               ("runID", "testID", "account", "elapsedMilliseconds", "code", "observedCount"))
        number(event["timestamp"])
        validate_build(event["build"])
        for field in ("processID", "traceID", "account", "runID"):
            if field in event:
                event[field] = identifier(event[field])
        if "testID" in event:
            matches(event["testID"], r"DH-[A-Z0-9-]{1,80}")
        require(STAGES.get(event["stage"]) == event["feature"] and event["kind"] in KINDS,
                "Unknown event type or feature")
        require(event.get("code") in CODES if event["kind"] == "failed" else "code" not in event,
                "Invalid failure code")
        if "elapsedMilliseconds" in event:
            integer(event["elapsedMilliseconds"])
        if event["stage"] in NETWORK_STAGES:
            require(event["kind"] == "observed" and "elapsedMilliseconds" in event
                    and event["elapsedMilliseconds"] <= 3_600_000, "Invalid network timing observation")
        if "observedCount" in event:
            integer(event["observedCount"], 1)
            require(event["stage"] in ("crashDelivery", "hangDelivery") and event["kind"] == "observed",
                    "Unexpected system diagnostic count")
    if version % 2 == 0:
        validate_run(results, events)
        manifest["acceptanceRun"] = results
    else:
        require(all("runID" not in event and "testID" not in event and event["stage"] != "acceptanceCase"
                    for event in events), "Unexpected acceptance event in daily report")
    return manifest, events


def validate_scenarios(items):
    require(isinstance(items, list) and 0 < len(items) <= len(SCENARIOS)
            and all(isinstance(item, str) and item in SCENARIOS for item in items)
            and len(set(items)) == len(items), "Invalid batch scenarios")


def validate_run(run, events):
    fields(run, ("id", "schemaVersion", "build", "startedAt", "finishedAt", "results"), ("batch",))
    run_id = identifier(run["id"])
    require(type(run["schemaVersion"]) is int and run["schemaVersion"] == 1, "Unknown run schema")
    validate_build(run["build"])
    started, finished = number(run["startedAt"]), number(run["finishedAt"])
    require(started <= finished and isinstance(run["results"], list)
            and len(run["results"]) <= 128, "Invalid run range or result count")
    links = {}
    ids = set()
    for result in run["results"]:
        fields(result, ("testID", "feature", "issue", "version", "kind", "traceID",
                        "outcome", "finishedAt", "blockingTests", "cleanupFailed"), ("startedAt", "reason"))
        for field in ("testID", "feature"):
            matches(result[field], r"DH-[A-Z0-9-]{1,80}")
        test = result["testID"]
        trace = identifier(result["traceID"])
        require(test not in ids and trace not in links, "Duplicate acceptance result")
        ids.add(test)
        links[trace] = test
        integer(result["issue"], 1)
        integer(result["version"], 1)
        require(result["kind"] in {"local", "remoteRead", "sideEffect", "manual"} and result["outcome"] in OUTCOMES
                and (result.get("reason") is None or result["reason"] in REASONS)
                and type(result["cleanupFailed"]) is bool and isinstance(result["blockingTests"], list),
                "Invalid acceptance verdict")
        require(started <= number(result.get("startedAt", started)) <= number(result["finishedAt"]) <= finished,
                "Invalid result timestamps")
    require(all(all(isinstance(test, str) and test in ids and test != result["testID"]
                    for test in result["blockingTests"]) for result in run["results"]), "Unknown blocking test")
    cases_by_id = {result["testID"]: result for result in run["results"]}
    for result in run["results"]:
        if result["outcome"] != "BLOCKED":
            continue
        causes = [cases_by_id[test] for test in result["blockingTests"]]
        if result.get("reason") == "dependency":
            require(causes and all(cause["outcome"] != "PASS" and cause["finishedAt"] <= result["finishedAt"]
                                   for cause in causes), "Dependency blocker conflicts with recorded outcomes")
        if result.get("reason") == "cleanup":
            require(all(cause["cleanupFailed"] and cause["finishedAt"] <= result["finishedAt"] for cause in causes),
                    "Cleanup blocker conflicts with recorded outcomes")
    require(all(event.get("runID") == run_id and links.get(event["traceID"]) == event.get("testID")
                and event["traceID"] in links and event["build"] == run["build"] for event in events),
            "Acceptance event linkage mismatch")
    if "batch" in run:
        batch = run["batch"]
        fields(batch, ("id", "scenario", "planned", "authorizedTests"), ("retestOf",))
        identifier(batch["id"])
        validate_scenarios(batch["planned"])
        require(batch["scenario"] in batch["planned"] and isinstance(batch["authorizedTests"], list),
                "Invalid batch authorization scope")
        gated = {result["testID"] for result in run["results"] if result["kind"] in ("remoteRead", "sideEffect")}
        require(all(isinstance(test, str) and test in gated for test in batch["authorizedTests"]),
                "Unknown authorized test")
        if "retestOf" in batch:
            require(identifier(batch["retestOf"]) != run_id and all(result["kind"] == "local" for result in run["results"]),
                    "Invalid automatic retest")


def load_batch(path):
    require(path.stat().st_size <= 16 * LIMIT, "Batch exceeds the size limit")
    with zipfile.ZipFile(path) as archive:
        members = archive.infolist()
        require(len(members) <= len(SCENARIOS) + 1 and len({m.filename for m in members}) == len(members)
                and all(m.file_size <= 2 * LIMIT for m in members), "Invalid batch archive entries")
        require("batch.json" in archive.namelist() and archive.getinfo("batch.json").file_size <= 4096,
                "Invalid batch index")
        batch = decode(archive.read("batch.json"))
        fields(batch, ("schemaVersion", "batchID", "planned", "runIDs"))
        require(integer(batch["schemaVersion"]) == 1, "Unsupported batch schema")
        batch_id = identifier(batch["batchID"])
        planned = batch["planned"]
        validate_scenarios(planned)
        require(isinstance(batch["runIDs"], list) and 0 < len(batch["runIDs"]) <= len(planned),
                "Invalid batch run list")
        ids = {identifier(item) for item in batch["runIDs"]}
        require(len(ids) == len(batch["runIDs"]), "Duplicate batch run")
        paths = {f"run-{item}.zip": identifier(item) for item in batch["runIDs"]}
        require(set(archive.namelist()) == set(paths) | {"batch.json"}, "Batch archive membership mismatch")
        reports = []
        runs_by_id = {}
        seen = set()
        for name, run_id in paths.items():
            manifest, events = load_report(io.BytesIO(archive.read(name)))
            run = manifest.get("acceptanceRun")
            require(run is not None and identifier(run["id"]) == run_id and "batch" in run, "Wrong nested run")
            context = run["batch"]
            require(identifier(context["id"]) == batch_id and context["planned"] == planned
                    and context["scenario"] not in seen, "Batch context mismatch")
            runs_by_id[run_id] = run
            seen.add(context["scenario"])
            reports.append((manifest, events))
        for run in runs_by_id.values():
            if source_id := run["batch"].get("retestOf"):
                source = runs_by_id.get(identifier(source_id))
                require(source is not None and source["finishedAt"] <= run["startedAt"],
                        "Retest source is missing or started too late")
                verify_retest(source, run)
    return planned, seen, reports


def retests(run):
    eligible = [result for result in run["results"] if result["kind"] in ("local", "remoteRead")]
    selected = {result["testID"] for result in eligible if result["outcome"] == "FAIL"}
    while True:
        expanded = selected | {result["testID"] for result in eligible if result["blockingTests"]
                               and selected.issuperset(result["blockingTests"])}
        if expanded == selected:
            return sorted(selected)
        selected = expanded


def verify_retest(source, run):
    require(source["build"] == run["build"], "Retest build differs from its source")
    targets = {case["testID"] for case in run["results"]}
    require(any(case["kind"] == "local" and case["outcome"] == "FAIL" and case["testID"] in targets
                for case in source["results"]), "Retest did not include a failed local source case")


def failure_key(result, events):
    if result["outcome"] != "FAIL":
        return None
    parts = [result["testID"], f'v{result["version"]}', result.get("reason", "unspecified")]
    for event in events:
        if (event["traceID"].lower() == result["traceID"].lower() and
                event["kind"] == "failed" and event["stage"] != "acceptanceCase"):
            parts.extend((event["feature"], event["stage"], event["code"]))
            break
    return "/".join(parts)


TRIAGE_ISSUES = {"DH-COOKIE": (41, 54), "DH-PLATFORM": (52,), "DH-DEVICE-ACCEPTANCE-INFRA": (52,),
                 "DH-NOTIFY": (52,), "DH-SEND-LEDGER": (43,), "DH-NETWORK": (52,),
                 "DH-BACKUP": (41,), "DH-MUSE-AUTH": (42,), "DH-NOISE": (42,),
                 "DH-HARK-REST": (42,), "DH-MUSE-SUB": (42,), "DH-QUOTA": (42,),
                 "DH-PROXY-DNS": (41, 52), "DH-PROXY-SUB": (47,), "DH-FP-STREAM": (46,)}


def failure_fingerprint(event):
    return f'{event["feature"]}/{event["stage"]}/{event["code"]}'


def triage(manifest, events):
    run = manifest.get("acceptanceRun")
    context = run.get("batch", {}) if run else {}
    cases = run["results"] if run else []
    verdicts = {identifier(case["traceID"]): case["outcome"] for case in cases}
    first_failures = {}
    acceptance_events = {}
    for event in events:
        if event["kind"] == "failed":
            first_failures.setdefault(event["traceID"], event)
        if event["stage"] == "acceptanceCase":
            acceptance_events.setdefault(event["traceID"], set()).add(event["kind"])
    grouped = {}
    for event in first_failures.values():
        fingerprint = failure_fingerprint(event)
        group = grouped.setdefault(fingerprint, {
            "fingerprint": fingerprint, "relatedIssues": TRIAGE_ISSUES.get(event["feature"], ()),
            "rootCause": "UNVERIFIED", "traceCount": 0, "evidenceBuilds": set(), "tests": set(),
            "acceptanceOutcomes": {},
        })
        group["traceCount"] += 1
        outcome = verdicts.get(event["traceID"], "NO_LINKED_VERDICT")
        outcomes = group["acceptanceOutcomes"]
        outcomes[outcome] = outcomes.get(outcome, 0) + 1
        group["evidenceBuilds"].add(event["build"].get("gitSHA") or "UNVERIFIED")
        if event.get("testID"):
            group["tests"].add(event["testID"])
    for group in grouped.values():
        group["evidenceBuilds"] = sorted(group["evidenceBuilds"])
        group["tests"] = sorted(group["tests"])
    results = []
    for case in cases:
        trace = identifier(case["traceID"])
        linked = first_failures.get(trace)
        recorded_kinds = acceptance_events.get(trace, set())
        expected_terminal = {"PASS": "succeeded", "FAIL": "failed", "CANCELLED": "cancelled"}.get(
            case["outcome"], "observed")
        event_gaps = []
        if "startedAt" in case and "started" not in recorded_kinds:
            event_gaps.append("acceptanceStart")
        if case.get("reason") != "interruption" and expected_terminal not in recorded_kinds:
            event_gaps.append("acceptanceVerdict")
        results.append({"testID": case["testID"], "outcome": case["outcome"], "reason": case.get("reason"),
                        "kind": case["kind"], "reportedIssue": case["issue"], "blockingTests": case["blockingTests"],
                        "cleanupFailed": case["cleanupFailed"], "eventEvidenceGaps": event_gaps,
                        "fingerprint": failure_fingerprint(linked) if linked else None,
                        "failureKey": failure_key(case, events)})
    export_build = manifest["build"]
    run_build = run["build"] if run else {}
    return {"schemaVersion": 1, "exportBuild": export_build.get("gitSHA") or "UNVERIFIED",
            "exportCatalog": export_build["testCatalogVersion"],
            "runBuild": (run_build.get("gitSHA") or "UNVERIFIED") if run else None,
            "runCatalog": run_build.get("testCatalogVersion"),
            "scenario": context.get("scenario"), "recordedAuthorizedTests": context.get("authorizedTests"),
            "retestCandidates": retests(run) if run else [],
            "protocolEventCount": manifest.get("protocolEventCount"),
            "networkMetricCount": manifest.get("networkMetricCount"),
            "businessStateAtExport": manifest.get("businessStateAtExport"),
            "environment": manifest["executionEnvironment"], "missingEvidence": sorted(manifest["missingEvidence"]),
            "failures": [grouped[key] for key in sorted(grouped)], "results": results}


def describe(manifest, events):
    build = manifest["build"]
    lines = [
        f'Export build {build["version"]} ({build["number"]}) {build["bundleID"]} '
        f'{build.get("gitSHA", "UNVERIFIED")} · catalog {build["testCatalogVersion"]}',
        f'{manifest["executionEnvironment"]}: {manifest["deviceModel"]} · iOS {manifest["systemVersion"]}',
        f'Events: {len(events)} · Missing: {", ".join(manifest["missingEvidence"])}',
    ]
    if warning := manifest.get("persistenceIssue"):
        lines.append(f"Journal: {warning}")
    if "protocolEventCount" in manifest:
        lines.append(f'Protocol events: {manifest["protocolEventCount"]}')
    if "networkMetricCount" in manifest:
        lines.append(f'Network timing observations: {manifest["networkMetricCount"]}')
    if (accounts := (manifest.get("businessStateAtExport") or {}).get("accounts")) is not None:
        lines.append(f'Account state at export: Muse {accounts["muse"]}, Hark {accounts["hark"]}, '
                     f'authenticated {accounts["authenticated"]}, proxy configured {accounts["configuredProxy"]}, '
                     f'cleanup reservations {accounts["cleanupReservations"]}')
    if (pending := (manifest.get("businessStateAtExport") or {}).get("unresolvedSends")) is not None:
        lines.append(f"Unresolved sends at export: {pending}")
    if run := manifest.get("acceptanceRun"):
        lines.append(f'Run build: {run["build"].get("gitSHA", "UNVERIFIED")} · catalog {run["build"]["testCatalogVersion"]}')
        if context := run.get("batch"):
            tests = ", ".join(context["authorizedTests"]) or "none"
            lines.append(f'Scenario: {context["scenario"]} · authorized tests: {tests}')
            if source := context.get("retestOf"):
                lines.append(f'Retest source run: {source}')
        if retry := retests(run):
            lines.append(f'Safe retest candidates: {", ".join(retry)} · requires applicable prerequisites and fresh authorization')
        for result in run["results"]:
            reason = f' ({result["reason"]})' if "reason" in result else ""
            blocked = f' · blocked by {", ".join(result["blockingTests"])}' if result["blockingTests"] else ""
            cleanup = " · cleanup failed" if result["cleanupFailed"] else ""
            lines.append(f'{result["testID"]}: {result["outcome"]}{reason}{blocked}{cleanup}')
            if key := failure_key(result, events):
                lines.append(f'  failure key: {key} · Issue #{result["issue"]}')
    traces = {}
    for event in events:
        traces.setdefault(event["traceID"], []).append(event)
    for trace, items in traces.items():
        first = items[0]
        sha = first["build"].get("gitSHA", "UNVERIFIED")
        name = first.get("testID", first["feature"])
        lines.append(f'{name} {trace} · event build {sha}')
        pending = {}
        terminal = None
        for event in items:
            stage, kind = event["stage"], event["kind"]
            if kind == "observed":
                details = f' · aggregate {event["observedCount"]}' if "observedCount" in event else ""
                if stage in NETWORK_STAGES:
                    details = f' · {event["elapsedMilliseconds"]} ms'
                lines.append(f"  observed {stage}{details}")
            elif kind == "started":
                pending[stage] = pending.get(stage, 0) + 1
            else:
                if pending.get(stage, 0) > 1:
                    pending[stage] -= 1
                else:
                    pending.pop(stage, None)
                terminal = event
        if terminal is None and not pending:
            continue
        entered = any(event["stage"] == "previewTapped" for event in items)
        failure_index = next((i for i, event in enumerate(items) if event["kind"] == "failed"), len(items))
        success = next((event["stage"] for event in reversed(items[:failure_index])
                        if event["kind"] == "succeeded"), "UNOBSERVED")
        if any(event["stage"] in ("previewTapped", "readInput", "decodeInput", "validateInput") for event in items):
            lines.append(f'  preview tap: {"observed" if entered else "unobserved"}')
        lines.append(f'  last successful stage: {success}')
        if failure_index < len(items):
            failure = items[failure_index]
            fingerprint = f'{failure["feature"]}/{failure["stage"]}/{failure["code"]}'
            lines.append(f'  first observed failure: {fingerprint} · root cause: UNVERIFIED')
        elif terminal is not None:
            lines.append(f'  last observed outcome: {terminal["kind"]} {terminal["stage"]}')
        for stage in pending:
            lines.append(f"  missing terminal evidence: {stage} · outcome: UNVERIFIED")
        rollback = next((event for event in reversed(items) if event["stage"] == "backupRestoreRollback"), None)
        if rollback:
            status = "completed" if rollback["kind"] == "succeeded" else "UNVERIFIED"
            reason = f' ({rollback["code"]})' if "code" in rollback else ""
            lines.append(f"  backup restore cleanup: {status}{reason}")
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--require-sha", help="Require the exporter and every recorded event to match this commit")
    parser.add_argument("--require-catalog", type=int, help="Require the same test catalog version throughout the report")
    parser.add_argument("--require-device-bundle", metavar="BUNDLE_ID",
                        help="Require iPhone execution metadata and this bundle ID throughout the report")
    parser.add_argument("--require-pass", action="append", default=[], metavar="TEST_ID",
                        help="Require a passed case with linked start and verdict events; may be repeated")
    parser.add_argument("--expect-cookie-preview", action="store_true",
                        help="Require complete, distinct success and rejected-domain preview traces")
    parser.add_argument("--triage-json", action="store_true",
                        help="Emit redacted failure fingerprints, related issues and reported test dependencies")
    args = parser.parse_args()
    try:
        require(args.archive.stat().st_size <= 16 * LIMIT, "Report exceeds the size limit")
        with zipfile.ZipFile(args.archive) as archive:
            batch_report = "batch.json" in archive.namelist()
        if batch_report:
            require(not args.expect_cookie_preview, "Cookie fixture flag expects a single report")
            planned, seen, reports = load_batch(args.archive)
            missing = [item for item in planned if item not in seen]
            for manifest, events in reports:
                verify_build(manifest, events, args.require_sha, args.require_catalog, args.require_device_bundle)
            require_linked_passes(reports, args.require_pass)
            if args.triage_json:
                print(json.dumps({"schemaVersion": 1, "unrecordedScenarios": missing,
                                  "reports": [triage(manifest, events) for manifest, events in reports]}, indent=2))
                return 0
            print(f'Batch: {len(reports)}/{len(planned)} exported scenarios')
            print(f'Unrecorded scenarios: {", ".join(missing) or "none"}')
            for manifest, events in reports:
                print()
                print(describe(manifest, events))
            return 0
        manifest, events = load_report(args.archive)
        verify_build(manifest, events, args.require_sha, args.require_catalog, args.require_device_bundle)
        require_linked_passes([(manifest, events)], args.require_pass)
        if args.expect_cookie_preview:
            traces = {}
            for event in events:
                if event["feature"] == "DH-COOKIE":
                    traces.setdefault(event["traceID"], []).append(
                        (event["stage"], event["kind"], event.get("code")))
            prefix = [("previewTapped", "observed"), ("readInput", "started"), ("readInput", "succeeded"),
                      ("decodeInput", "started"), ("decodeInput", "succeeded"), ("validateInput", "started")]
            steps = [(stage, kind, None) for stage, kind in prefix]
            require(steps + [("validateInput", "succeeded", None)] in traces.values()
                    and steps + [("validateInput", "failed", "domainOutsideProvider")] in traces.values(),
                    "Missing complete successful and rejected Cookie preview traces")
        print(json.dumps(triage(manifest, events), indent=2) if args.triage_json else describe(manifest, events))
    except ValueError as error:
        # Only our own static error strings may be echoed. JSON errors may include input.
        detail = str(error) if type(error) is ValueError else "Invalid report data"
        print(f"Invalid diagnostic report: {detail}", file=sys.stderr)
        return 1
    except (OSError, zipfile.BadZipFile, TypeError, RecursionError, OverflowError, RuntimeError, NotImplementedError):
        print("Invalid diagnostic report: cannot read or validate archive", file=sys.stderr)
        return 1
    return 0


def verify_build(manifest, events, sha, catalog, device_bundle=None):
    builds = [manifest["build"], *(event["build"] for event in events)]
    if "acceptanceRun" in manifest:
        builds.append(manifest["acceptanceRun"]["build"])
    if sha is not None:
        matches(sha, r"[0-9a-f]{40}")
        require(all(info.get("gitSHA") == sha for info in builds), "Build SHA mismatch")
    if catalog is not None:
        require(all(info["testCatalogVersion"] == catalog for info in builds), "Test catalog version mismatch")
    if device_bundle is not None:
        require(manifest["executionEnvironment"] == "device", "Report does not declare device execution")
        require(all(info["bundleID"] == device_bundle for info in builds), "Device bundle ID mismatch")


def require_linked_passes(reports, test_ids):
    remaining = set(test_ids)
    if not remaining:
        return
    for test_id in remaining:
        matches(test_id, r"DH-[A-Z0-9-]{1,80}")
    for manifest, events in reports:
        records = {}
        for event in events:
            if event["stage"] == "acceptanceCase":
                records.setdefault(event["traceID"], []).append(event["kind"])
        for case in manifest.get("acceptanceRun", {}).get("results", ()):
            if case["testID"] not in remaining or case["outcome"] != "PASS" or case["cleanupFailed"] or "startedAt" not in case:
                continue
            trace = identifier(case["traceID"])
            if records.get(trace) == ["started", "succeeded"]:
                remaining.remove(case["testID"])
    require(not remaining, "Missing linked PASS evidence for " + ", ".join(sorted(remaining)))


if __name__ == "__main__":
    sys.exit(main())

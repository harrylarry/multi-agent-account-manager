#!/usr/bin/env python3
"""Validate a Diehao M1 ZIP and print per-trace evidence without extracting files."""

import argparse
import json
import math
import re
import sys
import uuid
import zipfile
from pathlib import Path

FILES = {"manifest.json", "summary.md", "events.jsonl"}
STAGES = {
    **dict.fromkeys(("previewTapped", "readInput", "decodeInput", "validateInput"), "DH-COOKIE"),
    **dict.fromkeys(("launch", "active", "background", "memoryWarning", "readAccountSnapshot",
                     "crashDelivery", "hangDelivery"), "DH-PLATFORM"),
    "acceptanceCase": "DH-DEVICE-ACCEPTANCE-INFRA",
}
KINDS = {"observed", "started", "succeeded", "failed", "cancelled"}
CODES = {"inputRejected", "domainOutsideProvider", "snapshotUnavailable", "acceptanceFailed"}
GAPS = {"automatedRun", "networkMetrics", "protocolEvents", "businessState",
        "installationSignature", "buildGitSHA", "matchingEvents", "incompleteRunEvents"}
OUTCOMES = {"PASS", "FAIL", "BLOCKED", "SKIPPED", "CANCELLED", "NEEDS_MANUAL", "UNVERIFIED"}
REASONS = {"assertion", "dependency", "prerequisite", "authorization", "timeout", "cancellation",
           "interruption", "cleanup", "evidenceMissing"}
LIMIT = 1024 * 1024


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
    require(path.stat().st_size <= 2 * LIMIT, "ZIP exceeds the size limit")
    with zipfile.ZipFile(path) as archive:
        members = archive.infolist()
        names = {item.filename for item in members}
        require(len(members) == len(names) and names in (FILES, FILES | {"test-results.json"}),
                "Unexpected archive entries")
        require(sum(item.file_size for item in members) <= LIMIT, "Archive exceeds the uncompressed size limit")
        manifest = decode(archive.read("manifest.json"))
        results = decode(archive.read("test-results.json")) if "test-results.json" in names else None
        # Check the ZIP CRC for all files, and never display free-form archive text.
        archive.read("summary.md").decode("utf-8")
        events = [decode(line) for line in archive.read("events.jsonl").splitlines()]
    fields(manifest, ("schemaVersion", "reportID", "exportedAt", "build", "deviceModel", "systemVersion",
                      "executionEnvironment", "scope", "eventCount", "missingEvidence"), ("persistenceIssue",))
    version = integer(manifest["schemaVersion"])
    require(version in (1, 2) and (version == 2) == ("test-results.json" in names),
            "Unsupported schema version or archive entries")
    identifier(manifest["reportID"])
    number(manifest["exportedAt"])
    validate_build(manifest["build"])
    matches(manifest["deviceModel"], r"[A-Za-z0-9_,.-]{1,32}")
    matches(manifest["systemVersion"], r"[0-9]+(?:\.[0-9]+){0,3}")
    require(manifest["executionEnvironment"] in ("device", "simulator"), "Invalid execution environment")
    require(isinstance(manifest["missingEvidence"], list)
            and all(gap in GAPS for gap in manifest["missingEvidence"]), "Unknown evidence gap")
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
        if "observedCount" in event:
            integer(event["observedCount"], 1)
            require(event["stage"] in ("crashDelivery", "hangDelivery") and event["kind"] == "observed",
                    "Unexpected system diagnostic count")
    if version == 2:
        validate_run(results, events)
        manifest["acceptanceRun"] = results
    else:
        require(all("runID" not in event and "testID" not in event and event["stage"] != "acceptanceCase"
                    for event in events), "Unexpected acceptance event in daily report")
    return manifest, events


def validate_run(run, events):
    fields(run, ("id", "schemaVersion", "build", "startedAt", "finishedAt", "results"))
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
    require(all(event.get("runID") == run_id and links.get(event["traceID"]) == event.get("testID")
                and event["traceID"] in links and event["build"] == run["build"] for event in events),
            "Acceptance event linkage mismatch")


TRIAGE_ISSUES = {"DH-COOKIE": (41, 54), "DH-PLATFORM": (52,), "DH-DEVICE-ACCEPTANCE-INFRA": (52,)}


def failure_fingerprint(event):
    return f'{event["feature"]}/{event["stage"]}/{event["code"]}'


def triage(manifest, events):
    first_failures = {}
    for event in events:
        if event["kind"] == "failed":
            first_failures.setdefault(event["traceID"], event)
    grouped = {}
    for event in first_failures.values():
        fingerprint = failure_fingerprint(event)
        group = grouped.setdefault(fingerprint, {
            "fingerprint": fingerprint, "relatedIssues": TRIAGE_ISSUES.get(event["feature"], ()),
            "rootCause": "UNVERIFIED", "traceCount": 0, "evidenceBuilds": set(), "tests": set(),
        })
        group["traceCount"] += 1
        group["evidenceBuilds"].add(event["build"].get("gitSHA") or "UNVERIFIED")
        if event.get("testID"):
            group["tests"].add(event["testID"])
    for group in grouped.values():
        group["evidenceBuilds"] = sorted(group["evidenceBuilds"])
        group["tests"] = sorted(group["tests"])
    results = []
    for case in manifest.get("acceptanceRun", {}).get("results", ()):
        linked = first_failures.get(identifier(case["traceID"]))
        results.append({"testID": case["testID"], "outcome": case["outcome"], "reason": case.get("reason"),
                        "reportedIssue": case["issue"], "blockingTests": case["blockingTests"],
                        "cleanupFailed": case["cleanupFailed"],
                        "fingerprint": failure_fingerprint(linked) if linked else None})
    return {"schemaVersion": 1, "exportBuild": manifest["build"].get("gitSHA") or "UNVERIFIED",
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
    if run := manifest.get("acceptanceRun"):
        lines.append(f'Run build: {run["build"].get("gitSHA", "UNVERIFIED")}')
        for result in run["results"]:
            reason = f' ({result["reason"]})' if "reason" in result else ""
            blocked = f' · blocked by {", ".join(result["blockingTests"])}' if result["blockingTests"] else ""
            cleanup = " · cleanup failed" if result["cleanupFailed"] else ""
            lines.append(f'{result["testID"]}: {result["outcome"]}{reason}{blocked}{cleanup}')
    traces = {}
    for event in events:
        traces.setdefault(event["traceID"], []).append(event)
    for trace, items in traces.items():
        first = items[0]
        sha = first["build"].get("gitSHA", "UNVERIFIED")
        lines.append(f'{first["feature"]} {trace} · event build {sha}')
        pending = {}
        terminal = None
        for event in items:
            stage, kind = event["stage"], event["kind"]
            if kind == "observed":
                count = f' · aggregate {event["observedCount"]}' if "observedCount" in event else ""
                lines.append(f"  observed {stage}{count}")
            elif kind == "started":
                pending[stage] = None
            else:
                pending.pop(stage, None)
                terminal = event
        if terminal is None and not pending:
            continue
        entered = any(event["stage"] == "previewTapped" for event in items)
        failure_index = next((i for i, event in enumerate(items) if event["kind"] == "failed"), len(items))
        success = next((event["stage"] for event in reversed(items[:failure_index])
                        if event["kind"] == "succeeded"), "UNOBSERVED")
        entry = f'preview tap: {"observed" if entered else "unobserved"} · ' if first["feature"] == "DH-COOKIE" else ""
        lines.append(f"  {entry}last successful stage: {success}")
        if failure_index < len(items):
            failure = items[failure_index]
            fingerprint = failure_fingerprint(failure)
            lines.append(f'  first observed failure: {fingerprint} · root cause: UNVERIFIED')
        elif terminal is not None:
            lines.append(f'  last observed outcome: {terminal["kind"]} {terminal["stage"]}')
        for stage in pending:
            lines.append(f"  missing terminal evidence: {stage} · outcome: UNVERIFIED")
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--require-sha", help="Require the exporter and every recorded event to match this commit")
    parser.add_argument("--expect-cookie-preview", action="store_true",
                        help="Require complete, distinct success and rejected-domain preview traces")
    parser.add_argument("--triage-json", action="store_true",
                        help="Emit redacted failure fingerprints, related issues and reported test dependencies")
    args = parser.parse_args()
    try:
        manifest, events = load_report(args.archive)
        if args.require_sha:
            matches(args.require_sha, r"[0-9a-f]{40}")
            builds = [manifest["build"], *(event["build"] for event in events)]
            if "acceptanceRun" in manifest:
                builds.append(manifest["acceptanceRun"]["build"])
            require(all(info.get("gitSHA") == args.require_sha for info in builds),
                    "Build SHA mismatch")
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


if __name__ == "__main__":
    sys.exit(main())

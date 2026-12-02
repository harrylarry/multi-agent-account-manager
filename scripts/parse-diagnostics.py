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
    "proxySubscriptionRefresh": "DH-PROXY-SUB",
}
KINDS = {"observed", "started", "succeeded", "failed", "cancelled"}
CODES = {"inputRejected", "domainOutsideProvider", "snapshotUnavailable", "operationFailed"}
GAPS = {"automatedRun", "networkMetrics", "protocolEvents", "businessState",
        "installationSignature", "buildGitSHA", "matchingEvents"}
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
        require(len(members) == len(FILES) and {item.filename for item in members} == FILES,
                "Unexpected archive entries")
        require(sum(item.file_size for item in members) <= LIMIT, "Archive exceeds the uncompressed size limit")
        manifest = decode(archive.read("manifest.json"))
        # Check the ZIP CRC for all files, and never display free-form archive text.
        archive.read("summary.md").decode("utf-8")
        events = [decode(line) for line in archive.read("events.jsonl").splitlines()]
    fields(manifest, ("schemaVersion", "reportID", "exportedAt", "build", "deviceModel", "systemVersion",
                      "executionEnvironment", "scope", "eventCount", "missingEvidence"), ("persistenceIssue",))
    require(integer(manifest["schemaVersion"]) == 1, "Unsupported schema version")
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
    return manifest, events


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
    traces = {}
    for event in events:
        traces.setdefault(event["traceID"], []).append(event)
    for trace, items in traces.items():
        first = items[0]
        sha = first["build"].get("gitSHA", "UNVERIFIED")
        lines.append(f'{first["feature"]} {trace} · event build {sha}')
        if len(items) == 1 and first["kind"] == "observed":
            count = f' · aggregate {first["observedCount"]}' if "observedCount" in first else ""
            lines.append(f'  observed {first["stage"]}{count}')
            continue
        entered = any(event["stage"] == "previewTapped" for event in items)
        failure_index = next((i for i, event in enumerate(items) if event["kind"] == "failed"), len(items))
        success = next((event["stage"] for event in reversed(items[:failure_index])
                        if event["kind"] == "succeeded"), "UNOBSERVED")
        lines.append(f'  preview tap: {"observed" if entered else "unobserved"} · last successful stage: {success}')
        if failure_index < len(items):
            failure = items[failure_index]
            fingerprint = f'{failure["feature"]}/{failure["stage"]}/{failure["code"]}'
            lines.append(f'  first observed failure: {fingerprint} · root cause: UNVERIFIED')
        elif items[-1]["kind"] == "started":
            lines.append(f'  missing terminal evidence: {items[-1]["stage"]} · outcome: UNVERIFIED')
        else:
            lines.append(f'  last observed outcome: {items[-1]["kind"]} {items[-1]["stage"]}')
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--require-sha", help="Require the exporter and every recorded event to match this commit")
    parser.add_argument("--expect-cookie-preview", action="store_true",
                        help="Require complete, distinct success and rejected-domain preview traces")
    args = parser.parse_args()
    try:
        manifest, events = load_report(args.archive)
        if args.require_sha:
            matches(args.require_sha, r"[0-9a-f]{40}")
            require(all(info.get("gitSHA") == args.require_sha
                        for info in [manifest["build"], *(event["build"] for event in events)]),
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
        print(describe(manifest, events))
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

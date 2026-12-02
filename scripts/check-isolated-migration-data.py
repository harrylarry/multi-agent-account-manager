"""Seed and independently verify synthetic data across an in-place simulator upgrade."""

import argparse
import hashlib
import json
from pathlib import Path


ACCOUNT = "8915f479-4e7e-42b3-b313-83430010883d"
THREAD = "9473b732-2493-40c2-b2de-6e45a1813116"
ATTEMPT = {"send_id": "ordinary", "account_uuid": ACCOUNT, "conversation_id": THREAD,
           "digest": hashlib.sha256(b"migration fixture").hexdigest(), "started_at_ms": 2,
           "kind": "NEW_MUSE_CONVERSATION"}
ACCOUNT_FILE = {"version": 2, "accounts": [{"uuid": ACCOUNT, "providerId": "muse",
                "alias": "Upgrade fixture", "authState": "logged_out", "createdAtMs": 1,
                "timezone": "Asia/Shanghai", "group": "Fixture", "language": "zh-CN"}]}
CACHE = b"[]\n"
RETIRED = ("rooms-v1.json", "backup-restore-v1.json", "send-ledger.json.tmp")


def encoded(value):
    return (json.dumps(value, sort_keys=True) + "\n").encode()


def seed(data):
    data.mkdir(parents=True, exist_ok=True)
    (data / "accounts.json").write_bytes(encoded(ACCOUNT_FILE))
    (data / "sessions-cache-v2.json").write_bytes(CACHE)
    journal = {"version": 1, "attempts": [
        {**ATTEMPT, "status": "IN_FLIGHT"},
        {**ATTEMPT, "send_id": "retired", "kind": "ROOM_MESSAGE", "status": "IN_FLIGHT"},
    ]}
    (data / "send-ledger.json").write_bytes(encoded(journal))
    for filename in RETIRED:
        (data / filename).write_bytes(b"synthetic retired record\n")


def verify(data):
    verify_retained_files(data)
    if any((data / filename).exists() for filename in RETIRED):
        raise ValueError("Retired local data still exists")
    journal = json.loads((data / "send-ledger.json").read_bytes())
    attempts = journal.get("attempts", [])
    if journal.get("version") != 1 or len(attempts) != 1:
        raise ValueError("Unexpected number of surviving send attempts")
    if any(attempts[0].get(key) != value for key, value in ATTEMPT.items()):
        raise ValueError("Ordinary send evidence changed")
    if attempts[0].get("status") != "UNKNOWN":
        raise ValueError("Uncertain send was not retained as UNKNOWN")
    return hashlib.sha256((data / "send-ledger.json").read_bytes()).hexdigest()


def verify_retained_files(data):
    if (data / "accounts.json").read_bytes() != encoded(ACCOUNT_FILE):
        raise ValueError("Account metadata changed during startup")
    if (data / "sessions-cache-v2.json").read_bytes() != CACHE:
        raise ValueError("Session cache changed during startup")


def verify_preserved(data):
    verify_retained_files(data)
    if any(not (data / filename).is_file() for filename in RETIRED):
        raise ValueError("Some pre-migration data did not survive the update install")
    journal = json.loads((data / "send-ledger.json").read_bytes())
    attempts = journal.get("attempts", [])
    if journal.get("version") != 1 or [entry.get("send_id") for entry in attempts] != ["ordinary", "retired"]:
        raise ValueError("The original journal did not survive the update install")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("seed", "preserved", "verify"))
    parser.add_argument("container", type=Path)
    args = parser.parse_args()
    data = args.container / "Library" / "Application Support" / "com.ldjx.accountmanager"
    if args.mode == "seed":
        seed(data)
    elif args.mode == "preserved":
        verify_preserved(data)
    else:
        print(verify(data))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Convert a Codex notify payload into a minimal, privacy-safe state file."""

from __future__ import annotations

import hashlib
import json
import os
import sys
import tempfile
import time
from pathlib import Path


def main() -> int:
    if len(sys.argv) != 2:
        return 0
    try:
        payload = json.loads(sys.argv[1])
    except (TypeError, json.JSONDecodeError):
        return 0
    if not isinstance(payload, dict) or payload.get("type") != "agent-turn-complete":
        return 0

    thread_id = payload.get("thread-id")
    anonymous_id = hashlib.sha256(thread_id.encode()).hexdigest()[:12] if isinstance(thread_id, str) else None
    state = {
        "event": "completed",
        "thread": anonymous_id,
        "observedAt": int(time.time()),
    }
    destination = Path(os.environ.get("NOTCH_METRICS_NOTIFY_STATE", "/tmp/notch-metrics-codex-notify.json"))
    destination.parent.mkdir(parents=True, exist_ok=True)
    handle, temporary = tempfile.mkstemp(prefix=destination.name + ".", dir=destination.parent)
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as output:
            json.dump(state, output, separators=(",", ":"), sort_keys=True)
        os.replace(temporary, destination)
    finally:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

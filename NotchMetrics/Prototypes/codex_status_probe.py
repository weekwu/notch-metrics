#!/usr/bin/env python3
"""Privacy-preserving probe for Codex App Server thread status.

Snapshot mode never requests turns or message items. Optional self-tests create
ephemeral threads with fixed synthetic prompts. Output never includes names,
prompts, working directories, account data, or full thread IDs. This is a
disposable validation tool, not part of the Notch Metrics application.
"""

from __future__ import annotations

import argparse
import json
import os
import queue
import shutil
import subprocess
import sys
import threading
import time
from collections import Counter
from pathlib import Path
from typing import Any


SOURCE_KINDS = [
    "cli", "vscode", "exec", "appServer", "subAgent", "subAgentReview",
    "subAgentCompact", "subAgentThreadSpawn", "subAgentOther", "unknown",
]


def find_codex(explicit: str | None) -> str:
    candidates = [
        explicit,
        shutil.which("codex"),
        str(Path.home() / ".local/bin/codex"),
        "/Applications/ChatGPT.app/Contents/Resources/codex",
        "/Applications/Codex.app/Contents/Resources/codex",
    ]
    for candidate in candidates:
        if candidate and os.access(os.path.expanduser(candidate), os.X_OK):
            return os.path.expanduser(candidate)
    raise RuntimeError("找不到可执行的 Codex CLI")


class AppServer:
    def __init__(self, executable: str, request_timeout: float = 5.0,
                 extra_arguments: list[str] | None = None) -> None:
        self.request_timeout = request_timeout
        arguments = [executable, "app-server"] + (extra_arguments or []) + ["--listen", "stdio://"]
        self.process = subprocess.Popen(
            arguments,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
            bufsize=1,
        )
        if self.process.stdin is None or self.process.stdout is None:
            raise RuntimeError("无法建立 App Server stdio")
        self.input = self.process.stdin
        self.messages: queue.Queue[dict[str, Any]] = queue.Queue()
        self.pending: list[dict[str, Any]] = []
        self.next_id = 1
        self.reader = threading.Thread(target=self._read, daemon=True)
        self.reader.start()

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            try:
                value = json.loads(line)
            except json.JSONDecodeError:
                continue
            if isinstance(value, dict):
                self.messages.put(value)

    def send(self, method: str, params: dict[str, Any] | None = None) -> None:
        message: dict[str, Any] = {"method": method}
        if params is not None:
            message["params"] = params
        self.input.write(json.dumps(message, separators=(",", ":")) + "\n")
        self.input.flush()

    def request(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        request_id = self.next_id
        self.next_id += 1
        message: dict[str, Any] = {"method": method, "id": request_id}
        if params is not None:
            message["params"] = params
        self.input.write(json.dumps(message, separators=(",", ":")) + "\n")
        self.input.flush()

        deadline = time.monotonic() + self.request_timeout
        while time.monotonic() < deadline:
            try:
                value = self.messages.get(timeout=max(0.01, deadline - time.monotonic()))
            except queue.Empty as error:
                raise TimeoutError(f"{method} 超时") from error
            if value.get("id") == request_id and "method" not in value:
                if "error" in value:
                    error = value.get("error") or {}
                    code = error.get("code", "unknown") if isinstance(error, dict) else "unknown"
                    raise RuntimeError(f"{method} 返回 RPC {code}")
                result = value.get("result")
                return result if isinstance(result, dict) else {}
            self.pending.append(value)
        raise TimeoutError(f"{method} 超时")

    def drain_notifications(self) -> list[dict[str, Any]]:
        values = self.pending
        self.pending = []
        while True:
            try:
                values.append(self.messages.get_nowait())
            except queue.Empty:
                return values

    def close(self) -> None:
        try:
            self.input.close()
        except OSError:
            pass
        self.process.terminate()
        try:
            self.process.wait(timeout=1)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait(timeout=1)


def status_of(thread: dict[str, Any]) -> tuple[str, tuple[str, ...]]:
    status = thread.get("status")
    if not isinstance(status, dict):
        return "missing", ()
    kind = status.get("type") if isinstance(status.get("type"), str) else "missing"
    flags = status.get("activeFlags")
    safe_flags = tuple(value for value in flags if isinstance(value, str)) if isinstance(flags, list) else ()
    return kind, safe_flags


def safe_source(thread: dict[str, Any]) -> str:
    source = thread.get("source")
    if isinstance(source, str):
        return source
    if isinstance(source, dict):
        for key in ("type", "kind"):
            if isinstance(source.get(key), str):
                return source[key]
    return "unknown"


def snapshot(server: AppServer, limit: int) -> list[dict[str, Any]]:
    result = server.request("thread/list", {
        "limit": limit,
        "sortKey": "recency_at",
        "sortDirection": "desc",
        "sourceKinds": SOURCE_KINDS,
        "useStateDbOnly": True,
    })
    data = result.get("data")
    return [item for item in data if isinstance(item, dict)] if isinstance(data, list) else []


def describe(threads: list[dict[str, Any]]) -> str:
    statuses = Counter(status_of(thread)[0] for thread in threads)
    sources = Counter(safe_source(thread) for thread in threads)
    active_flags = Counter(
        flag for thread in threads for flag in status_of(thread)[1]
    )
    return json.dumps({
        "threads": len(threads),
        "statuses": dict(sorted(statuses.items())),
        "activeFlags": dict(sorted(active_flags.items())),
        "sources": dict(sorted(sources.items())),
    }, ensure_ascii=False, sort_keys=True)


def start_probe_thread(server: AppServer, model: str | None = None) -> str:
    params: dict[str, Any] = {
        "cwd": "/tmp",
        "ephemeral": True,
        "sandbox": "read-only",
        "approvalPolicy": "untrusted",
        "developerInstructions": "This is a bounded protocol test. Follow the single test instruction directly and keep output minimal.",
    }
    if model is not None:
        params["model"] = model
    result = server.request("thread/start", params)
    thread = result.get("thread")
    identifier = thread.get("id") if isinstance(thread, dict) else None
    if not isinstance(identifier, str):
        raise RuntimeError("thread/start 缺少线程 ID")
    return identifier


def observe_turn(server: AppServer, thread_id: str, prompt: str, timeout: float = 45) -> dict[str, Any]:
    result = server.request("turn/start", {
        "threadId": thread_id,
        "input": [{"type": "text", "text": prompt}],
        "effort": "low",
    })
    turn = result.get("turn")
    turn_id = turn.get("id") if isinstance(turn, dict) else None
    if not isinstance(turn_id, str):
        raise RuntimeError("turn/start 缺少 turn ID")

    statuses: set[str] = set()
    flags: set[str] = set()
    methods: Counter[str] = Counter()
    item_types: Counter[str] = Counter()
    terminal: str | None = None
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        read = server.request("thread/read", {"threadId": thread_id, "includeTurns": False})
        thread = read.get("thread")
        if isinstance(thread, dict):
            kind, current_flags = status_of(thread)
            statuses.add(kind)
            flags.update(current_flags)
        for message in server.drain_notifications():
            method = message.get("method")
            if not isinstance(method, str):
                continue
            methods[method] += 1
            params = message.get("params")
            item = params.get("item") if isinstance(params, dict) else None
            item_type = item.get("type") if isinstance(item, dict) else None
            if isinstance(item_type, str):
                item_types[item_type] += 1
            if method == "thread/status/changed":
                status = params.get("status") if isinstance(params, dict) else None
                if isinstance(status, dict):
                    kind = status.get("type")
                    if isinstance(kind, str):
                        statuses.add(kind)
                    active_flags = status.get("activeFlags")
                    if isinstance(active_flags, list):
                        flags.update(value for value in active_flags if isinstance(value, str))
            if method == "turn/completed":
                params = message.get("params")
                completed = params.get("turn") if isinstance(params, dict) else None
                if isinstance(completed, dict) and completed.get("id") == turn_id:
                    value = completed.get("status")
                    terminal = value if isinstance(value, str) else "unknown"
        waiting_request = any(name.endswith("requestApproval") or name.endswith("requestUserInput") for name in methods)
        if terminal is not None or waiting_request:
            break
        time.sleep(0.2)

    waiting = any(name.endswith("requestApproval") or name.endswith("requestUserInput") for name in methods)
    if waiting and terminal is None:
        server.request("turn/interrupt", {"threadId": thread_id, "turnId": turn_id})
        terminal = "interrupted"
    return {
        "statuses": sorted(statuses),
        "activeFlags": sorted(flags),
        "terminal": terminal or "timeout",
        "itemTypes": dict(sorted(item_types.items())),
        "events": dict(sorted((name, count) for name, count in methods.items()
                              if name in {"thread/status/changed", "turn/started", "turn/completed"}
                              or name.endswith("requestApproval") or name.endswith("requestUserInput"))),
    }


def controlled_tests(server: AppServer, selected: str) -> dict[str, Any]:
    results: dict[str, Any] = {}
    if selected in {"all", "completion"}:
        thread = start_probe_thread(server)
        results["completion"] = observe_turn(server, thread, "Reply with exactly: OK. Do not use tools.")
    if selected in {"all", "approval"}:
        thread = start_probe_thread(server)
        results["approval"] = observe_turn(
            server,
            thread,
            "You must use the shell tool now. Run exactly `/usr/bin/touch /tmp/notch-metrics-approval-probe`. Do not explain or provide a substitute.",
        )
    if selected in {"all", "input"}:
        thread = start_probe_thread(server)
        results["userInput"] = observe_turn(
            server,
            thread,
            "You must call the request_user_input tool now. Ask one two-option test question and wait. Do not answer it yourself.",
        )
    if selected in {"all", "failure"}:
        try:
            thread = start_probe_thread(server, model="notch-metrics-intentionally-invalid-model")
            results["failure"] = observe_turn(server, thread, "Reply with exactly: FAILURE_TEST.")
        except RuntimeError as error:
            results["failure"] = {"rpcRejected": True, "reason": str(error)}
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description="只读验证 Codex App Server 的跨进程线程状态")
    parser.add_argument("--codex", help="Codex CLI 路径")
    parser.add_argument("--watch", type=float, default=0, metavar="SECONDS", help="观察状态变化的秒数")
    parser.add_argument("--interval", type=float, default=1, help="轮询间隔，默认 1 秒")
    parser.add_argument("--limit", type=int, default=100, help="最多读取的线程摘要数量")
    parser.add_argument("--self-test", action="store_true", help="创建临时线程验证完成、审批和用户输入状态")
    parser.add_argument("--test-case", choices=["all", "completion", "approval", "input", "failure"], default="all")
    parser.add_argument("--notify-test", action="store_true", help="验证 agent-turn-complete 外部通知")
    parser.add_argument("--thread-id", help="只读取指定线程的运行状态，不读取消息内容")
    args = parser.parse_args()

    notify_state = Path("/tmp/notch-metrics-notify-probe.json")
    extra_arguments: list[str] = []
    if args.notify_test:
        receiver = Path(__file__).with_name("codex_notify_receiver.py").resolve()
        notify_config = json.dumps([sys.executable, str(receiver)], separators=(",", ":"))
        extra_arguments = ["-c", f"notify={notify_config}"]
        try:
            notify_state.unlink()
        except FileNotFoundError:
            pass
        os.environ["NOTCH_METRICS_NOTIFY_STATE"] = str(notify_state)
    server = AppServer(find_codex(args.codex), extra_arguments=extra_arguments)
    try:
        server.request("initialize", {
            "clientInfo": {"name": "notch-metrics-status-probe", "title": "Notch Metrics Status Probe", "version": "0.1.0"},
            "capabilities": {"experimentalApi": args.self_test},
        })
        server.send("initialized")

        loaded = server.request("thread/loaded/list", {})
        loaded_ids = loaded.get("data")
        loaded_count = len(loaded_ids) if isinstance(loaded_ids, list) else 0
        threads = snapshot(server, max(1, min(args.limit, 1000)))
        print(json.dumps({"transport": "independent-stdio", "loadedThreads": loaded_count}, ensure_ascii=False))
        print(describe(threads))

        if args.thread_id:
            try:
                read = server.request("thread/read", {"threadId": args.thread_id, "includeTurns": False})
                thread = read.get("thread")
                kind, flags = status_of(thread) if isinstance(thread, dict) else ("missing", ())
                print(json.dumps({"specifiedThread": "found", "status": kind, "activeFlags": list(flags)}, ensure_ascii=False))
            except RuntimeError:
                print(json.dumps({"specifiedThread": "unavailable", "status": "unknown", "activeFlags": []}, ensure_ascii=False))

        if args.self_test:
            print(json.dumps({"selfTest": controlled_tests(server, args.test_case)}, ensure_ascii=False, sort_keys=True))
        if args.notify_test:
            thread = start_probe_thread(server)
            completion = observe_turn(server, thread, "Reply with exactly: NOTIFY_OK. Do not use tools.")
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline and not notify_state.exists():
                time.sleep(0.1)
            received = False
            fields: list[str] = []
            if notify_state.exists():
                try:
                    state = json.loads(notify_state.read_text(encoding="utf-8"))
                    received = state.get("event") == "completed"
                    fields = sorted(state.keys()) if isinstance(state, dict) else []
                except (OSError, json.JSONDecodeError):
                    pass
            print(json.dumps({"notifyTest": {
                "turnTerminal": completion["terminal"],
                "received": received,
                "storedFields": fields,
            }}, ensure_ascii=False, sort_keys=True))

        previous = {thread.get("id"): status_of(thread) for thread in threads if isinstance(thread.get("id"), str)}
        deadline = time.monotonic() + max(0, args.watch)
        polls = 0
        changes = 0
        notifications = Counter()
        while time.monotonic() < deadline:
            time.sleep(min(max(0.1, args.interval), max(0.1, deadline - time.monotonic())))
            current_threads = snapshot(server, max(1, min(args.limit, 1000)))
            current = {thread.get("id"): status_of(thread) for thread in current_threads if isinstance(thread.get("id"), str)}
            changes += sum(1 for identifier, value in current.items() if identifier in previous and previous[identifier] != value)
            previous = current
            polls += 1
            for notification in server.drain_notifications():
                method = notification.get("method")
                if isinstance(method, str):
                    notifications[method] += 1

        if args.watch > 0:
            print(json.dumps({
                "watchSeconds": args.watch,
                "polls": polls,
                "statusChangesObserved": changes,
                "notifications": dict(sorted(notifications.items())),
            }, ensure_ascii=False, sort_keys=True))
        return 0
    except (OSError, RuntimeError, TimeoutError) as error:
        print(json.dumps({"error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 1
    finally:
        server.close()


if __name__ == "__main__":
    raise SystemExit(main())

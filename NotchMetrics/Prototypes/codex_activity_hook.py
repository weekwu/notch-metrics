#!/usr/bin/env python3
"""Privacy-minimal Codex hook bridge prototype for Notch Metrics.

Only event name, a coarse state, and an allowlisted action label are persisted.
All other hook input (commands, paths, prompts, tool arguments/results) is dropped.
"""

from __future__ import annotations

import json
import os
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


def default_state_path() -> Path:
    override = os.environ.get("NOTCH_METRICS_ACTIVITY_DEFAULT_PATH")
    if override:
        return Path(override)
    return Path.home() / "Library/Application Support/NotchMetrics/codex-activity.json"


def safe_label(tool_name: str) -> str:
    name = tool_name.lower()
    if "request_user_input" in name or "requestuserinput" in name:
        return "等待你的输入"
    if "permission" in name or "approval" in name:
        return "等待批准"
    if "subagent" in name or "spawn_agent" in name or "launch_agent" in name:
        return "启动并行代理"
    if "read_thread" in name or "list_threads" in name:
        return "查看 Codex 任务"
    if "web_search" in name:
        return "搜索网页"
    if "web__run" in name or "browser" in name:
        return "网页操作"
    if name in {"bash", "exec_command", "shell_command"} or "terminal" in name or "shell" in name:
        return "运行命令"
    if name in {"read", "read_file", "readfile", "open_file", "list_dir"} or any(
        token in name for token in ("__read", "__open_file", "__list_dir", "__read_file")
    ):
        return "读取文件"
    if name in {"write", "edit", "apply_patch", "write_file", "edit_file"} or any(
        token in name for token in ("__write", "__edit", "__apply_patch")
    ):
        return "修改文件"
    if any(token in name for token in ("search", "grep", "glob", "find")):
        return "搜索项目"
    if "image" in name or "imagegen" in name:
        return "生成图像"
    if name.startswith("mcp__"):
        return "调用外部工具"
    return "执行工具步骤"


def summarize(event: dict[str, Any], previous: dict[str, Any] | None = None) -> dict[str, Any] | None:
    event_name = event.get("hook_event_name")
    if not isinstance(event_name, str):
        return None

    tool_name = event.get("tool_name")
    safe_tool_name = tool_name if isinstance(tool_name, str) else ""

    now = datetime.now(timezone.utc).isoformat(timespec="seconds")
    previous = previous or {}
    # Migrate the old prototype format without allowing status text to replace an
    # already captured action.
    last_action = previous.get("lastAction")
    if not isinstance(last_action, str):
        old_title = previous.get("title")
        last_action = old_title if isinstance(old_title, str) and old_title not in {
            "本轮已完成", "任务已中断", "等待批准", "任务继续中"
        } else ""
    last_action_state = previous.get("lastActionState")
    if not isinstance(last_action_state, str):
        last_action_state = "completed" if last_action else ""
    last_action_at = previous.get("lastActionAt")
    if not isinstance(last_action_at, str):
        last_action_at = previous.get("observedAt", "") if last_action else ""

    tool_call_count = previous.get("toolCallCount", 0)
    if not isinstance(tool_call_count, int) or tool_call_count < 0:
        tool_call_count = 0
    recent_actions = previous.get("recentActions", [])
    if not isinstance(recent_actions, list):
        recent_actions = []
    recent_actions = [value for value in recent_actions if isinstance(value, str)][-4:]
    waiting_for = previous.get("waitingFor", "")
    if not isinstance(waiting_for, str):
        waiting_for = ""

    if event_name in {"SessionStart", "UserPromptSubmit"}:
        tool_call_count = 0
        recent_actions = []
        last_action = ""
        last_action_state = ""
        last_action_at = ""
        waiting_for = ""
        state = "working"
    elif event_name in {"PreToolUse", "PostToolUse"}:
        label = safe_label(safe_tool_name)
        waiting_for = ""
        last_action = label
        last_action_state = "waiting" if label == "等待你的输入" else (
            "running" if event_name == "PreToolUse" else "completed"
        )
        last_action_at = now
        if event_name == "PreToolUse":
            tool_call_count += 1
            recent_actions.append(label)
            recent_actions = recent_actions[-4:]
        state = "awaiting_input" if label == "等待你的输入" else "working"
    elif event_name == "SubagentStart":
        waiting_for = ""
        last_action = "启动并行代理"
        last_action_state = "running"
        last_action_at = now
        recent_actions = (recent_actions + [last_action])[-4:]
        state = "working"
    elif event_name == "SubagentStop":
        waiting_for = ""
        last_action = "并行代理已返回"
        last_action_state = "completed"
        last_action_at = now
        recent_actions = (recent_actions + [last_action])[-4:]
        state = "working"
    elif event_name == "PermissionRequest":
        waiting_for = safe_label(safe_tool_name)
        state = "awaiting_approval"
    elif event_name == "SessionEnd":
        waiting_for = ""
        state = "session_ended"
    elif event_name == "Stop":
        waiting_for = ""
        state = "completed"
    elif event_name == "Interrupt":
        waiting_for = ""
        state = "interrupted"
    else:
        return None

    legacy_title = last_action or {
        "awaiting_approval": "等待批准",
        "awaiting_input": "等待你的输入",
        "completed": "本轮已完成",
        "interrupted": "任务已中断",
        "session_ended": "Codex 会话已结束",
    }.get(state, "任务继续中")
    return {
        "event": event_name,
        "state": state,
        # Keep the prior schema readable by an already-running app process.
        "title": legacy_title,
        "lastAction": last_action,
        "lastActionState": last_action_state,
        "lastActionAt": last_action_at,
        "toolCallCount": tool_call_count,
        "recentActions": recent_actions,
        "waitingFor": waiting_for,
        "observedAt": now,
    }


def write_state(state: dict[str, Any], path: Path) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        path.parent.chmod(0o700)
    except OSError:
        pass
    fd, temporary = tempfile.mkstemp(prefix=".codex-activity-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as output:
            json.dump(state, output, ensure_ascii=False, separators=(",", ":"))
            output.flush()
            os.fsync(output.fileno())
        os.chmod(temporary, 0o600)
        os.replace(temporary, path)
    finally:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def read_state(path: Path) -> dict[str, Any] | None:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
        return value if isinstance(value, dict) else None
    except (OSError, json.JSONDecodeError):
        return None


def main() -> int:
    try:
        event = json.load(sys.stdin)
        if not isinstance(event, dict):
            return 0
        target = Path(os.environ.get("NOTCH_METRICS_ACTIVITY_PATH", default_state_path()))
        state = summarize(event, read_state(target))
        if state is not None:
            write_state(state, target)
            # During the live probe, keep the temporary event file and mirror the
            # same sanitized record to the app's stable Application Support path.
            stable_path = default_state_path()
            if target != stable_path:
                write_state(summarize(event, read_state(stable_path)) or state, stable_path)
    except Exception:
        # Hooks must never block a Codex operation because the display bridge failed.
        return 0
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

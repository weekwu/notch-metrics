import importlib.util
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).with_name("codex_activity_hook.py")
SPEC = importlib.util.spec_from_file_location("codex_activity_hook", SCRIPT)
HOOK = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(HOOK)


class CodexActivityHookTests(unittest.TestCase):
    def test_only_safe_summary_is_written(self):
        event = {
            "hook_event_name": "PreToolUse",
            "tool_name": "Bash",
            "tool_input": {"command": "private command", "file_path": "/private/path"},
            "cwd": "/private/workspace",
            "session_id": "private-session-id",
        }
        with tempfile.TemporaryDirectory() as temporary:
            target = pathlib.Path(temporary) / "state.json"
            HOOK.write_state(HOOK.summarize(event), target)
            written = target.read_text()
            result = json.loads(written)
            mode = target.stat().st_mode & 0o777
        self.assertEqual(result["state"], "working")
        self.assertEqual(result["lastAction"], "运行命令")
        self.assertEqual(result["lastActionState"], "running")
        self.assertNotIn("private command", written)
        self.assertNotIn("/private/path", written)
        self.assertNotIn("private-session-id", written)
        self.assertEqual(mode, 0o600)

    def test_waiting_and_completion_states(self):
        self.assertEqual(HOOK.summarize({"hook_event_name": "PermissionRequest"})["state"], "awaiting_approval")
        self.assertEqual(HOOK.summarize({"hook_event_name": "PreToolUse", "tool_name": "request_user_input"})["state"], "awaiting_input")
        self.assertEqual(HOOK.summarize({"hook_event_name": "Stop"})["state"], "completed")

    def test_latest_action_survives_tool_return_and_stop(self):
        state = HOOK.summarize({"hook_event_name": "PreToolUse", "tool_name": "Bash"})
        self.assertEqual(state["lastActionState"], "running")
        state = HOOK.summarize({"hook_event_name": "PostToolUse", "tool_name": "Bash"}, state)
        action_time = state["lastActionAt"]
        self.assertEqual(state["lastAction"], "运行命令")
        self.assertEqual(state["lastActionState"], "completed")
        self.assertEqual(state["title"], "运行命令")
        state = HOOK.summarize({"hook_event_name": "Stop"}, state)
        self.assertEqual(state["state"], "completed")
        self.assertEqual(state["lastAction"], "运行命令")
        self.assertEqual(state["title"], "运行命令")
        self.assertEqual(state["lastActionAt"], action_time)

    def test_approval_state_preserves_latest_action(self):
        state = HOOK.summarize({"hook_event_name": "PostToolUse", "tool_name": "read_file"})
        state = HOOK.summarize({"hook_event_name": "PermissionRequest", "tool_name": "Bash",
                                "tool_input": {"description": "private command details"}}, state)
        self.assertEqual(state["state"], "awaiting_approval")
        self.assertEqual(state["lastAction"], "读取文件")
        self.assertEqual(state["waitingFor"], "运行命令")
        self.assertNotIn("private command details", json.dumps(state, ensure_ascii=False))

    def test_recent_safe_action_trail_and_tool_count(self):
        state = HOOK.summarize({"hook_event_name": "UserPromptSubmit"})
        for name in ("read_file", "apply_patch", "Bash"):
            state = HOOK.summarize({"hook_event_name": "PreToolUse", "tool_name": name}, state)
            state = HOOK.summarize({"hook_event_name": "PostToolUse", "tool_name": name}, state)
        self.assertEqual(state["toolCallCount"], 3)
        self.assertEqual(state["recentActions"], ["读取文件", "修改文件", "运行命令"])
        self.assertNotIn("tool_input", state)

    def test_new_prompt_resets_current_turn_history(self):
        state = HOOK.summarize({"hook_event_name": "PreToolUse", "tool_name": "Bash"})
        state = HOOK.summarize({"hook_event_name": "UserPromptSubmit"}, state)
        self.assertEqual(state["toolCallCount"], 0)
        self.assertEqual(state["recentActions"], [])
        self.assertEqual(state["state"], "working")

    def test_subagent_and_session_lifecycle_are_summarized_without_transcript(self):
        state = HOOK.summarize({"hook_event_name": "SubagentStart", "agent_type": "private profile"})
        state = HOOK.summarize({
            "hook_event_name": "SubagentStop",
            "agent_type": "private profile",
            "last_assistant_message": "private result",
        }, state)
        self.assertEqual(state["recentActions"], ["启动并行代理", "并行代理已返回"])
        self.assertNotIn("private profile", json.dumps(state, ensure_ascii=False))
        self.assertNotIn("private result", json.dumps(state, ensure_ascii=False))
        state = HOOK.summarize({"hook_event_name": "SessionEnd"}, state)
        self.assertEqual(state["state"], "session_ended")

    def test_cli_reads_event_and_exits_without_raw_output(self):
        event = {"hook_event_name": "PreToolUse", "tool_name": "apply_patch", "tool_input": {"command": "secret"}}
        with tempfile.TemporaryDirectory() as temporary:
            target = pathlib.Path(temporary) / "nested" / "state.json"
            stable = pathlib.Path(temporary) / "stable.json"
            environment = dict(os.environ, NOTCH_METRICS_ACTIVITY_PATH=str(target),
                               NOTCH_METRICS_ACTIVITY_DEFAULT_PATH=str(stable))
            result = subprocess.run([sys.executable, str(SCRIPT)], input=json.dumps(event), text=True,
                                    capture_output=True, env=environment, check=False)
            self.assertEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
            self.assertEqual(json.loads(target.read_text())["lastAction"], "修改文件")
            self.assertEqual(json.loads(stable.read_text())["lastAction"], "修改文件")


if __name__ == "__main__":
    unittest.main()

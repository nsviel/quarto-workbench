"""Small provider protocol checks without credentials or network use."""

import contextlib
import io
import json
from pathlib import Path
import sys
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str((Path(__file__).resolve().parents[1] / "src/assistant/assistant_request.py").resolve().parent))

from assistant_protocol import AuthenticationError, RequestError
import assistant_request
from assistant_request import read_events
import claude_adapter
import codex_adapter
import provider_login


class ProviderProtocolTests(unittest.TestCase):
    def test_packaged_claude_uses_the_binary_inside_the_sandbox(self):
        packaged = Path("/opt/claude-code/bin/claude")
        with patch.object(Path, "is_file", lambda path: path == packaged):
            self.assertEqual(claude_adapter.executable(), Path("/usr/bin/claude"))
            self.assertEqual(claude_adapter.executable(sandboxed=True), packaged)

    def test_native_structured_output(self):
        result = {"answer": "Synthetic"}
        claude = [
            {"type": "system", "subtype": "init", "tools": ["StructuredOutput"],
             "plugins": [{"name": "cc-plugin-sec-default"}]},
            {"type": "result", "subtype": "success", "structured_output": result},
        ]
        codex = [
            {"type": "item.completed", "item": {"type": "agent_message", "text": '{"answer":"Synthetic"}'}},
            {"type": "turn.completed"},
        ]
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(claude_adapter.read(iter(claude)), result)
            self.assertEqual(codex_adapter.read(iter(codex)), result)

    def test_claude_repeated_wire_output_exceeds_former_cumulative_limit(self):
        result = {"events": [{"source": "page 1", "note": "é" * 80000}]}
        events = [
            {"type": "system", "subtype": "init", "tools": ["StructuredOutput"]},
            {"type": "assistant", "message": {"content": [
                {"type": "tool_use", "name": "StructuredOutput", "input": result}
            ]}},
            {"type": "result", "subtype": "success", "structured_output": result},
        ]
        wire = "".join(json.dumps(event, ensure_ascii=False) + "\n" for event in events).encode()
        self.assertGreater(len(wire), 256 * 1024)
        with tempfile.TemporaryFile() as source:
            source.write(wire)
            source.seek(0)
            with subprocess.Popen(["cat"], stdin=source, stdout=subprocess.PIPE) as process, \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(claude_adapter.read(read_events(process, "Claude")), result)

    def test_claude_token_limit_rejects_partial_result(self):
        events = [
            {"type": "system", "subtype": "init", "tools": ["StructuredOutput"]},
            {"type": "assistant", "message": {"content": [], "stop_reason": "max_tokens"}},
        ]
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaisesRegex(RequestError, "output token limit"):
            claude_adapter.read(events)

    def test_claude_streams_only_the_structured_answer(self):
        def event(kind, **fields):
            return {"type": "stream_event", "event": {"type": kind, "index": 1, **fields}}

        def delta(fragment):
            return event("content_block_delta",
                         delta={"type": "input_json_delta", "partial_json": fragment})

        events = [
            {"type": "system", "subtype": "init", "tools": ["StructuredOutput"]},
            event("content_block_start", content_block={"type": "tool_use", "name": "StructuredOutput"}),
            delta('{"answer":"First'),
            delta(r'\nSecond'),
            delta('"}'),
            {"type": "result", "subtype": "success", "structured_output": {"answer": "First\nSecond"}},
        ]
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            self.assertEqual(claude_adapter.read(events), {"answer": "First\nSecond"})
        fragments = [json.loads(line).get("previewDelta") for line in output.getvalue().splitlines()]
        self.assertEqual([fragment for fragment in fragments if fragment], ["First", "\nSecond"])

    def test_claude_disables_the_builtin_verbs_plugin(self):
        for command in (claude_adapter.metadata_command(), claude_adapter.quota_command()):
            settings = json.loads(command[command.index("--settings") + 1])
            self.assertIs(settings["enabledPlugins"]["cc-plugin-verbs@builtin"], False)

    def test_claude_refuses_extensions(self):
        for extra in ({"tools": ["Read"]}, {"mcp_servers": [{"name": "foreign"}]},
                      {"plugins": [{"name": "foreign"}]},
                      {"plugins": [{"name": "cc-plugin-verbs", "source": "cc-plugin-verbs@builtin"}]}):
            with self.subTest(extra=extra), self.assertRaisesRegex(RequestError, "unexpected tools or plugins"):
                claude_adapter.read(iter([{"type": "system", "subtype": "init", **extra}]))

    def test_codex_quota_only_sends_read_rpc(self):
        process = SimpleNamespace(stdin=io.BytesIO())
        events = iter([
            {"id": 1, "result": {}},
            {"id": 2, "result": {"rateLimits": {"primary": {
                "usedPercent": 28, "windowDurationMins": 300, "resetsAt": 1893456000}}}},
        ])
        self.assertEqual(codex_adapter.read_quota(process, events),
                         [{"window": "5h", "remaining": 72, "resetsAt": 1893456000}])
        methods = [json.loads(line)["method"] for line in process.stdin.getvalue().splitlines()]
        self.assertEqual(methods, ["initialize", "initialized", "account/rateLimits/read"])

    def test_sandbox_finds_network_runner_when_launched_through_symlink(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            link = root / "assistant_request.py"
            worker = Path(assistant_request.__file__).resolve()
            link.symlink_to(worker)
            credential = root / "auth.json"
            credential.touch()
            with patch.object(assistant_request, "__file__", str(link)), \
                    patch.object(assistant_request, "isolation", return_value=[]), \
                    patch.object(assistant_request, "isolated_python", return_value=[]) as mount:
                assistant_request.sandbox(codex_adapter, root, credential, root / "provider.sock")
            self.assertEqual(mount.call_args.args[1], (worker.parent / "providers/provider_network.py", "/runner.py"))

    def test_missing_codex_metadata_is_an_error_not_an_empty_catalog(self):
        for events in ([], [{"id": 1, "result": {}}]):
            with self.subTest(events=events), self.assertRaisesRegex(RequestError, "provider metadata"):
                codex_adapter.read_models(SimpleNamespace(stdin=io.BytesIO()), iter(events))

    def test_model_discovery_uses_metadata_only(self):
        codex = SimpleNamespace(stdin=io.BytesIO())
        models = codex_adapter.read_models(codex, iter([
            {"id": 1, "result": {}},
            {"id": 2, "result": {"data": [
                {"model": "available", "displayName": "Available",
                 "supportedReasoningEfforts": [{"reasoningEffort": "high"}]},
                {"model": "hidden", "displayName": "Hidden", "hidden": True}]}},
        ]))
        self.assertEqual(models, [{"id": "available", "label": "Available", "efforts": ["high"]}])
        methods = [json.loads(line)["method"] for line in codex.stdin.getvalue().splitlines()]
        self.assertEqual(methods, ["initialize", "initialized", "model/list"])

        claude = SimpleNamespace(stdin=io.BytesIO())
        models = claude_adapter.read_models(claude, iter([
            {"type": "control_response", "response": {"request_id": "models", "subtype": "success",
                "response": {"models": [{"value": "visible", "displayName": "Visible",
                                        "supportedEffortLevels": ["low", "max"]}]}}},
        ]))
        self.assertEqual(models, [{"id": "visible", "label": "Visible", "efforts": ["low", "max"]}])
        self.assertEqual(json.loads(claude.stdin.getvalue())["request"], {"subtype": "initialize"})

    def test_reasoning_is_forwarded_to_each_cli(self):
        codex = codex_adapter.codex_command("model", [], "high")
        self.assertIn('model_reasoning_effort="high"', codex)
        with tempfile.TemporaryDirectory() as temporary:
            command = claude_adapter.prepare({"prompt": "Synthetic", "schema": {},
                "model": "opus", "effort": "max"}, Path(temporary), [])
        self.assertEqual(command[command.index("--effort") + 1], "max")

    def test_claude_local_usage(self):
        def initialized(commands):
            return {"type": "control_response", "response": {
                "subtype": "success", "request_id": "quota", "response": {"commands": commands}}}

        process = SimpleNamespace(stdin=io.BytesIO())
        self.assertEqual(claude_adapter.read_quota(process, [initialized([])]), [])
        self.assertEqual(len(process.stdin.getvalue().splitlines()), 1)

        process = SimpleNamespace(stdin=io.BytesIO())
        events = [
            initialized([{"name": "usage"}]),
            {"type": "assistant", "usage_report": {"rate_limits": {"limits": [
                {"kind": "session", "group": "session", "percent": 28,
                 "resets_at": "2030-01-01T00:00:00Z"},
                {"kind": "weekly_all", "group": "weekly", "percent": 54}]}}},
            {"type": "result", "subtype": "success", "duration_api_ms": 0,
             "usage": {"input_tokens": 0, "output_tokens": 0}},
        ]
        self.assertEqual(claude_adapter.read_quota(process, events), [
            {"window": "5h", "remaining": 72, "resetsAt": 1893456000},
            {"window": "7d", "remaining": 46, "resetsAt": None},
        ])
        sent = [json.loads(line) for line in process.stdin.getvalue().splitlines()]
        self.assertEqual(sent[1]["message"]["content"], "/usage")
        events[-1]["usage"]["output_tokens"] = 1
        self.assertEqual(claude_adapter.read_quota(process, events), [])

    def test_claude_quota_requires_observed_utilization(self):
        def limit(**info):
            return {"type": "rate_limit_event", "rate_limit_info": {
                "status": "allowed", "rateLimitType": "five_hour", "resetsAt": 1893456000, **info}}

        events = [{"type": "system", "subtype": "init"}, limit(), limit(utilization=0.25),
                  {"type": "result", "subtype": "success", "structured_output": {"answer": "Test"}}]
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            claude_adapter.read(events)
        windows = [event["quota"] for line in output.getvalue().splitlines()
                   if "quota" in (event := json.loads(line))]
        self.assertEqual(windows, [
            [{"window": "5h", "remaining": None, "resetsAt": 1893456000}],
            [{"window": "5h", "remaining": 75, "resetsAt": 1893456000}],
        ])

    def test_authentication_and_quota_are_distinct(self):
        cases = [
            (claude_adapter, {"type": "result", "is_error": True, "result": "authentication_failed"}, True),
            (claude_adapter, {"type": "result", "is_error": True, "result": "rate_limit"}, False),
            (codex_adapter, {"type": "turn.failed", "error": {"message": "401 Unauthorized"}}, True),
            (codex_adapter, {"type": "turn.failed", "error": {"message": "429 rate limit"}}, False),
        ]
        for provider, event, auth in cases:
            with self.subTest(provider=provider.LABEL, event=event), self.assertRaises(RequestError) as caught:
                provider.read(iter([event]))
            self.assertEqual(isinstance(caught.exception, AuthenticationError), auth)

    def test_metadata_authentication_error_is_reported(self):
        failed = {"type": "result", "is_error": True, "result": "authentication required"}
        for reader in (claude_adapter.read_models, claude_adapter.read_quota):
            with self.assertRaises(AuthenticationError):
                reader(SimpleNamespace(stdin=io.BytesIO()), iter([failed]))
        with self.assertRaises(AuthenticationError):
            codex_adapter.read_quota(SimpleNamespace(stdin=io.BytesIO()), iter([
                {"id": 1, "result": {}}, {"id": 2, "error": {"message": "401 Unauthorized"}},
            ]))

    def test_sign_in_commands_are_the_providers_own(self):
        with patch.object(claude_adapter, "executable", return_value=Path("/x/claude")), \
                patch.object(codex_adapter, "executable", return_value=Path("/x/codex")):
            claude = ["/x/claude", "auth", "login", "--claudeai"]
            self.assertEqual(provider_login.command("claude", "browser"), claude)
            self.assertEqual(provider_login.command("claude", "terminal"), claude)
            browser = provider_login.command("codex", "browser")
            self.assertEqual(browser[:2], ["/x/codex", "login"])
            self.assertEqual(provider_login.command("codex", "terminal"), browser + ["--device-auth"])
            self.assertEqual(provider_login.command("codex", "status"), browser + ["status"])


if __name__ == "__main__":
    unittest.main()

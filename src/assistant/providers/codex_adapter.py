"""Codex CLI subscription adapter."""

import json
import os
from pathlib import Path

from assistant_protocol import AuthenticationError, RequestError, emit

LABEL = "Codex"
HOSTS = {b"chatgpt.com:443", b"auth.openai.com:443"}
ENVIRONMENT = {"CODEX_HOME": "/session"}
CREDENTIAL = "/session/auth.json"


def executable(*, sandboxed=False):
    return Path("/usr/bin/codex")


def credential_path():
    return Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex") / "auth.json"


def credential():
    auth = credential_path()
    try:
        with auth.open() as stream:
            session = json.loads(stream.read(64 * 1024))
        if session.get("auth_mode") != "chatgpt" or session.get("OPENAI_API_KEY"):
            raise ValueError
        del session
    except (ValueError, OSError, AttributeError):
        raise AuthenticationError("An existing file-backed Codex ChatGPT login is required.")
    return auth


def prepare(request, working, images):
    (working / "prompt").write_text(request["prompt"], encoding="utf-8")
    return codex_command(request.get("model"), images, request.get("effort"))


def base_command(*, extension_tools=False):
    command = [
        "/provider", "--ask-for-approval", "never", "--strict-config",
        "-c", 'forced_login_method="chatgpt"',
        "-c", 'cli_auth_credentials_store="file"',
        "-c", 'web_search="disabled"',
        "-c", 'check_for_update_on_startup=false',
    ]
    for name in ("shell_tool", "apps", "plugins", "hooks", "multi_agent", "multi_agent_v2",
                 "remote_plugin", "skill_mcp_dependency_install", "code_mode", "code_mode_host"):
        if not extension_tools or name != "code_mode_host":
            command += ["--disable", name]
    return command


def codex_command(model, images, effort=None):
    command = base_command() + ["exec", "--ignore-user-config", "--ignore-rules", "--ephemeral",
                "--skip-git-repo-check", "--sandbox", "read-only", "--json",
                "--output-schema", "/work/schema.json"]
    if model:
        command += ["--model", model]
    if effort:
        command += ["-c", f'model_reasoning_effort="{effort}"']
    for path in images:
        command += ["--image", "/work/" + path.name]
    return command + ["-"]


def extension_command():
    return ["--rpc", *base_command(extension_tools=True), "-c", 'sandbox_mode="read-only"',
            "app-server", "--listen", "stdio://"]


def metadata_command():
    return ["--rpc", *base_command(), "-c", 'sandbox_mode="read-only"',
            "app-server", "--listen", "stdio://"]


def metadata_result(process, events, method, params=None):
    def send(message):
        process.stdin.write((json.dumps(message) + "\n").encode())
        process.stdin.flush()

    def receive(request_id):
        for event in events:
            if event.get("id") != request_id:
                continue
            if isinstance(event.get("result"), dict):
                return event["result"]
            error = codex_error(str((event.get("error") or {}).get("message", "")))
            if isinstance(error, AuthenticationError):
                raise error
            break
        raise RequestError("Codex did not return valid provider metadata.")

    send({"id": 1, "method": "initialize", "params": {
        "clientInfo": {"name": "quickshell_assistant", "version": "1"}}})
    receive(1)
    send({"method": "initialized"})
    request = {"id": 2, "method": method}
    if params is not None:
        request["params"] = params
    send(request)
    return receive(2)


def read_models(process, events):
    result = metadata_result(process, events, "model/list", {"limit": 100, "includeHidden": False})
    return [{"id": row.get("model"), "label": row.get("displayName"),
             "efforts": [effort.get("reasoningEffort") for effort in row.get("supportedReasoningEfforts") or []]}
            for row in result.get("data", []) if not row.get("hidden")]


def read_quota(process, events):
    result = metadata_result(process, events, "account/rateLimits/read")
    bucket = (result.get("rateLimitsByLimitId") or {}).get("codex") or result.get("rateLimits") or {}
    windows = []
    for key in ("primary", "secondary"):
        window = bucket.get(key) or {}
        minutes = window.get("windowDurationMins")
        used = window.get("usedPercent")
        if type(minutes) is int and minutes > 0 and type(used) in (float, int) and 0 <= used <= 100:
            duration = (f"{minutes // 1440}d" if minutes % 1440 == 0
                        else f"{minutes // 60}h" if minutes % 60 == 0 else f"{minutes}m")
            windows.append({"window": duration, "remaining": 100 - used,
                            "resetsAt": window.get("resetsAt")})
    return windows


def codex_error(message):
    message = message.lower()
    if any(term in message for term in ("401", "unauthorized", "auth.json", "refresh token", "not logged in")):
        return AuthenticationError("Codex could not authenticate. Refresh the existing ChatGPT login in Codex.")
    if any(term in message for term in ("429", "usage limit", "rate limit")):
        return RequestError("The ChatGPT usage limit was reached.")
    if any(term in message for term in ("proxy", "connect", "dns", "network", "stream disconnected")):
        return RequestError("Codex could not reach ChatGPT through the isolated connection.")
    if any(term in message for term in ("model not found", "model is not available", "model is not supported",
                                       "unsupported model", "invalid effort", "reasoning effort is not supported")):
        return RequestError("Codex rejected the selected model or reasoning level.")
    return RequestError("Codex could not complete the request. Check the ChatGPT session and quota.")


def read(events):
    message = None
    completed = False
    for event in events:
        kind = event["type"]
        if kind.startswith("item."):
            item = event["item"]
            if item["type"] == "error":
                diagnostic = item.get("message", "")
                if diagnostic.startswith("Code Mode is unavailable because code-mode host is disabled."):
                    continue  # Expected advisory. The final turn must still succeed.
                raise codex_error(diagnostic)
            if item["type"] not in ("agent_message", "reasoning"):
                raise RequestError("Codex attempted an unavailable operation.")
            if kind == "item.completed" and item["type"] == "agent_message":
                message = item["text"]
        elif kind == "turn.completed":
            completed = True
        elif kind == "turn.started":
            emit(progress="Analyzing with Codex…")
        elif kind in ("error", "turn.failed"):
            raise codex_error(event.get("message") or event.get("error", {}).get("message", ""))
        elif kind != "thread.started":
            raise RequestError("Codex returned an unsupported event.")
    if not completed or message is None:
        raise RequestError("Codex did not return a complete draft. Check the ChatGPT session and isolation.")
    return json.loads(message)

"""Native Claude Code subscription adapter."""

import base64
from datetime import datetime
import json
import os
from pathlib import Path
import re
import shutil

from assistant_protocol import AuthenticationError, OutputLimitError, RequestError, emit

LABEL = "Claude"
HOSTS = {b"api.anthropic.com:443", b"claude.ai:443", b"platform.claude.com:443"}
ENVIRONMENT = {
    "CLAUDE_CONFIG_DIR": "/session",
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    "DISABLE_AUTOUPDATER": "1",
    "DISABLE_INSTALLATION_CHECKS": "1",
    "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL": "1",
    "NODE_EXTRA_CA_CERTS": "/etc/ssl/certs/ca-certificates.crt",
}
CREDENTIAL = "/session/.credentials.json"


def executable(*, sandboxed=False):
    packaged_binary = Path("/opt/claude-code/bin/claude")
    if packaged_binary.is_file():
        # The AUR launcher refers to /opt, which is absent in the sandbox.
        return packaged_binary if sandboxed else Path("/usr/bin/claude")
    installed = Path.home() / ".local/bin/claude"
    return installed if installed.is_file() else Path(shutil.which("claude") or "/usr/bin/claude")


def credential_path():
    policy = Path("/etc/claude-code")
    if any((policy / name).exists() for name in ("managed-settings.json", "managed-settings.d", "managed-mcp.json")):
        raise RequestError("This Claude installation has local managed policy. Consult your administrator before using it here.")
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude") / ".credentials.json"


def credential():
    path = credential_path()
    try:
        with path.open() as stream:
            value = json.loads(stream.read(64 * 1024))
        if set(value) != {"claudeAiOauth"} or not value["claudeAiOauth"].get("accessToken"):
            raise ValueError
    except (ValueError, OSError, TypeError, AttributeError):
        raise AuthenticationError("Claude authentication required. Sign in with your Claude plan in Claude Code.")
    return path


def base_command(allow_local_usage=False):
    settings = {
        "syncClaudeAiPlugins": False,
        "syncClaudeAiSkills": False,
        "disableClaudeAiConnectors": True,
        "disableAllHooks": True,
        "enabledPlugins": {"cc-plugin-" + name + "@builtin": False for name in
                           ("agents-md", "privacy", "plugin-authoring", "verbs")},
    }
    command = [
        "/provider", "--print", "--verbose", "--input-format", "stream-json",
        "--output-format", "stream-json", "--no-session-persistence",
        "--tools", "", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
        "--disallowedTools", "mcp__*", "--setting-sources", "",
        "--permission-mode", "dontAsk", "--permission-prompts", "none",
        "--safe-mode",
        "--settings", json.dumps(settings),
    ]
    if not allow_local_usage:
        command.append("--disable-slash-commands")
    return command


def with_auth_check(command):
    check = {
        "command": ["/provider", "auth", "status", "--json"],
        "expected": {"loggedIn": True, "authMethod": "claude.ai", "apiProvider": "firstParty"},
    }
    return ["--verify-auth", json.dumps(check), *command]



def metadata_command():
    return with_auth_check(["--rpc", *base_command()])


def quota_command():
    return with_auth_check(["--rpc", *base_command(allow_local_usage=True)])


def quota_windows(report):
    windows = []
    for row in (report.get("rate_limits") or {}).get("limits") or []:
        kind = row.get("kind")
        group = row.get("group")
        label = "5h" if kind == "session" else "7d" if group == "weekly" else kind
        scope = row.get("scope") or {}
        for dimension in ("model", "surface"):
            name = (scope.get(dimension) or {}).get("display_name")
            if name and label:
                label += " " + name
        if not label:
            continue
        used = row.get("percent")
        remaining = 100 - used if type(used) in (float, int) and 0 <= used <= 100 else None
        reset_at = row.get("resets_at")
        try:
            parsed = datetime.fromisoformat(reset_at) if reset_at else None
            reset = parsed.timestamp() if parsed and parsed.tzinfo else None
        except (ValueError, TypeError, OverflowError):
            reset = None
        windows.append({"window": label[:80], "remaining": remaining, "resetsAt": reset})
    return windows


def check_metadata_auth(event):
    if event.get("type") == "result" and event.get("is_error"):
        error = error_for(str(event.get("result") or event.get("errors", "")))
        if isinstance(error, AuthenticationError):
            raise error


def read_quota(process, events):
    def send(message):
        process.stdin.write((json.dumps(message) + "\n").encode())
        process.stdin.flush()

    send({"type": "control_request", "request_id": "quota",
          "request": {"subtype": "initialize"}})
    for event in events:
        check_metadata_auth(event)
        if event.get("type") == "control_response":
            response = event.get("response") or {}
            if response.get("request_id") != "quota":
                continue
            commands = (response.get("response") or {}).get("commands") or []
            if response.get("subtype") != "success" or not any(row.get("name") == "usage" for row in commands):
                return []
            break
        if event.get("type") == "result":
            return []
    else:
        return []

    # Claude Code dispatches an advertised built-in command locally. Never forward user text.
    send({"type": "user", "message": {"role": "user", "content": "/usage"}})
    windows = []
    for event in events:
        check_metadata_auth(event)
        if event.get("type") == "assistant" and isinstance(event.get("usage_report"), dict):
            windows = quota_windows(event["usage_report"])
        if event.get("type") == "result":
            usage = event.get("usage") or {}
            if (event.get("subtype") == "success" and event.get("duration_api_ms") == 0
                    and usage.get("input_tokens") == 0 and usage.get("output_tokens") == 0):
                return windows
            return []
    return []


def read_models(process, events):
    request = {"type": "control_request", "request_id": "models",
               "request": {"subtype": "initialize"}}
    process.stdin.write((json.dumps(request) + "\n").encode())
    process.stdin.flush()
    for event in events:
        check_metadata_auth(event)
        if event.get("type") == "control_response":
            response = event.get("response") or {}
            if response.get("request_id") == "models":
                if response.get("subtype") != "success":
                    break
                return [{"id": row.get("value"), "label": row.get("displayName"),
                         "efforts": row.get("supportedEffortLevels") or []
                         if row.get("supportsEffort") is not False else []}
                        for row in (response.get("response") or {}).get("models", [])]
        if event.get("type") == "result" and event.get("is_error"):
            break
    return []


def prepare(request, working, images):
    content = [{"type": "text", "text": request["prompt"]}]
    for path in images:
        mime = "image/png" if path.suffix == ".png" else "image/jpeg"
        content.append({"type": "image", "source": {
            "type": "base64", "media_type": mime,
            "data": base64.b64encode(path.read_bytes()).decode("ascii"),
        }})
    message = {"type": "user", "message": {"role": "user", "content": content}}
    (working / "prompt").write_text(json.dumps(message) + "\n", encoding="utf-8")
    command = base_command() + [
        "--json-schema", json.dumps(request["schema"]),
        "--system-prompt", "Follow the user request using only its supplied data.",
    ]
    if "answer" in request["schema"].get("required", []) and "events" not in request["schema"].get("properties", {}):
        command += ["--include-partial-messages"]
    if request.get("model"):
        command += ["--model", request["model"]]
    if request.get("effort"):
        command += ["--effort", request["effort"]]
    return with_auth_check(command)


def error_for(text):
    text = text.lower().replace("_", " ")
    if any(term in text for term in ("401", "403", "oauth", "authentication", "unauthorized", "not logged in", "/login")):
        return AuthenticationError("Claude authentication failed. Check your Claude Code login or your organization's permissions.")
    if any(term in text for term in ("429", "rate limit", "usage limit", "limit reached", "hit your limit", "quota")):
        return RequestError("The Claude subscription usage limit was reached.")
    if any(term in text for term in ("billing", "credit balance", "payment")):
        return RequestError("Claude rejected the request for billing or subscription reasons.")
    if any(term in text for term in ("model not found", "model is not available", "model is not supported",
                                       "unsupported model", "invalid effort", "reasoning effort is not supported")):
        return RequestError("Claude rejected the selected model or reasoning level.")
    return RequestError("Claude could not complete the request or returned no structured answer.")


# Decode only the complete characters already received inside the answer string.
ANSWER_PREFIX = re.compile(r'^\s*\{\s*"answer"\s*:\s*"((?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*)')


def partial_answer(data):
    match = ANSWER_PREFIX.match(data)
    if not match:
        return ""
    text = json.loads('"' + match[1] + '"')
    # A Unicode surrogate pair can be split across chunks.
    return text[:-1] if text and 0xd800 <= ord(text[-1]) <= 0xdbff else text


def read(events):
    result = None
    started = False
    output_index = None
    partial = ""
    displayed = ""
    for event in events:
        kind = event["type"]
        subtype = event.get("subtype")
        if kind == "system" and subtype == "init":
            plugins = event.get("plugins", [])
            # Team Claude Code reports its own policy component as a bundled plugin.
            if (set(event.get("tools", [])) - {"StructuredOutput"}
                    or event.get("mcp_servers")
                    or any(plugin.get("name") != "cc-plugin-sec-default" for plugin in plugins)):
                raise RequestError("Claude initialized with unexpected tools or plugins.")
            started = True
            emit(progress="Analyzing with Claude…")
        elif kind == "stream_event" and started and not event.get("parent_tool_use_id"):
            fragment = event["event"]
            if fragment["type"] == "content_block_start":
                block = fragment["content_block"]
                if (block["type"] == "server_tool_use"
                        or (block["type"] == "tool_use" and block["name"] != "StructuredOutput")):
                    raise RequestError("Claude attempted an unavailable operation.")
                if block["type"] == "tool_use":
                    output_index = fragment["index"]
                    partial = ""
                    if displayed:
                        emit(preview="")
                        displayed = ""
            elif (fragment["type"] == "content_block_delta" and output_index is not None
                  and fragment["index"] == output_index):
                delta = fragment["delta"]
                if delta["type"] == "input_json_delta" and len(partial) < 72000:
                    partial += delta["partial_json"]
                    answer = partial_answer(partial)[:12000]
                    if len(answer) > len(displayed):
                        emit(previewDelta=answer[len(displayed):])
                        displayed = answer
            elif fragment["type"] == "content_block_stop" and fragment["index"] == output_index:
                output_index = None
        elif kind == "assistant":
            if event["message"].get("stop_reason") == "max_tokens":
                raise OutputLimitError("Claude reached its output token limit before completing the structured result.")
            for item in event["message"]["content"]:
                if (item["type"] == "server_tool_use"
                        or (item["type"] == "tool_use" and item["name"] != "StructuredOutput")):
                    raise RequestError("Claude attempted an unavailable operation.")
            if event.get("error"):
                raise error_for(event["error"])
        elif kind == "rate_limit_event":
            info = event.get("rate_limit_info") or {}
            label = {"five_hour": "5h", "seven_day": "7d",
                     "seven_day_sonnet": "7d Sonnet", "seven_day_opus": "7d Opus"}.get(info.get("rateLimitType"))
            used = info.get("utilization")
            remaining = (1 - used) * 100 if type(used) in (float, int) and 0 <= used <= 1 else None
            if label or remaining is not None:
                emit(quota=[{"window": label or "Plan", "remaining": remaining,
                             "resetsAt": info.get("resetsAt")}])
            if info.get("status") == "rejected":
                raise RequestError("The Claude subscription usage limit was reached.")
        elif kind == "result":
            if event.get("is_error") or subtype != "success":
                raise error_for(str(event.get("result") or event.get("errors", "")))
            result = event.get("structured_output")
    if not started or not isinstance(result, dict):
        raise RequestError("Claude did not return a complete structured answer.")
    return result

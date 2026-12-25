"""Delegate sign-in to the installed provider CLI."""

import json
import os
from pathlib import Path
import subprocess
import sys

sys.path.append(str(Path(__file__).resolve().parents[1]))     # assistant_protocol

import claude_adapter
import codex_adapter
from assistant_protocol import RequestError

CODEX_FILE_STORE = ["-c", 'cli_auth_credentials_store="file"']


def command(provider, action):
    if provider == "claude":
        executable = str(claude_adapter.executable())
        return [executable, "auth", "status", "--json"] if action == "status" else [
            executable, "auth", "login", "--claudeai"]
    if provider == "codex":
        args = [str(codex_adapter.executable()), "login", *CODEX_FILE_STORE]
        return args + {"status": ["status"], "browser": [], "terminal": ["--device-auth"]}[action]
    raise ValueError("Unknown provider")


def status(provider):
    # The CLI reports the authentication mode. Inspect only the existence of the
    # native login file, since the isolated inference worker needs file-backed auth.
    if provider == "claude":
        path = claude_adapter.credential_path()
    else:
        path = codex_adapter.credential_path()
    result = subprocess.run(command(provider, "status"), stdin=subprocess.DEVNULL,
                            capture_output=True, timeout=8)
    if result.returncode or not path.is_file():
        return False
    if provider == "claude":
        value = json.loads(result.stdout)
        return (value.get("loggedIn") is True and value.get("authMethod") == "claude.ai"
                and value.get("apiProvider") == "firstParty")
    return any(line.strip() == b"Logged in using ChatGPT"
               for line in result.stdout.splitlines() + result.stderr.splitlines())


def main(argv):
    try:
        provider, action = argv
        if provider not in ("claude", "codex") or action not in ("browser", "terminal", "status"):
            return 2
        if action == "status":
            return 0 if status(provider) else 1
        args = command(provider, action)
        if provider == "claude":
            claude_adapter.credential_path()  # Apply the same managed-policy check as inference.
        os.chdir(Path.home())
        if action == "browser":
            with open(os.devnull, "wb") as stream:
                for descriptor in (1, 2):
                    os.dup2(stream.fileno(), descriptor)
        os.execv(args[0], args)
    except (OSError, ValueError, AttributeError, RequestError, subprocess.SubprocessError):
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

"""One isolated synthetic probe. Run directly on the desktop with Bubblewrap."""

import json
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str((Path(__file__).resolve().parents[1] / "src/assistant/assistant_request.py").resolve().parent))

from assistant_request import provider_request
import claude_adapter
import codex_adapter


def main():
    with tempfile.TemporaryDirectory(prefix="quickshell-ai-test-", dir="/tmp") as directory:
        root = Path(directory)
        auth = root / "auth.json"
        auth.write_text(json.dumps({"auth_mode": "chatgpt", "fixture": "synthetic"}))
        canary = root / "private.txt"
        canary.write_text("synthetic private data")
        request = {"schema": {"type": "object"},
                   "hidden": [str(canary), str(Path.home()), str(Path.cwd() / ".git")]}
        for provider in (claude_adapter, codex_adapter):
            work = root / provider.LABEL
            work.mkdir()
            other = codex_adapter if provider is claude_adapter else claude_adapter
            denied_host = sorted(other.HOSTS)[0].decode("ascii")
            result = provider_request(provider, {**request, "deniedHost": denied_host}, work, auth, probe=True)
            if result != "Confinement OK":
                raise SystemExit(f"{provider.LABEL}: confinement probe failed.")
            print(f"{provider.LABEL}: {result}")


if __name__ == "__main__":
    main()

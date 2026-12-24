"""Resolve the Terminal selector and open a project through a managed SSH alias."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import quote

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from system import dotfiles_paths


def editor():
    for name in ("zed", "zeditor"):
        executable = shutil.which(name) or shutil.which(str(Path.home() / ".local/bin" / name))
        if executable:
            return executable
    return None


def destinations(enrollment):
    import inventory  # Heavy, and useless to who only asks for the editor.

    if not (enrollment / "admin").is_file():
        return []
    pins = Path.home() / ".ssh/dotfiles-admin-hosts"
    if not pins.is_file():
        return []
    pinned_keys = set(pins.read_text().splitlines())
    hosts = []
    for host, address, user, key in inventory.administrative_targets(enrollment):
        if f"{address} {key}" not in pinned_keys:
            continue
        result = subprocess.run(["ssh", "-G", "--", host], capture_output=True, text=True, timeout=5)
        if result.returncode:
            continue
        config = dict(line.split(" ", 1) for line in result.stdout.splitlines())
        expected = {
            "hostname": address, "user": user, "port": "22",
            "hostkeyalias": address, "hostkeyalgorithms": "ssh-ed25519",
            "userknownhostsfile": str(pins), "globalknownhostsfile": "none",
            "identityagent": "none", "identitiesonly": "yes",
            "preferredauthentications": "publickey",
        }
        identities = [line.partition(" ")[2] for line in result.stdout.splitlines()
                      if line.startswith("identityfile ")]
        # OpenSSH accumulates IdentityFile entries from later includes as well.
        # The managed alias must still offer the enrolled identity first.
        if (all(config.get(name) == value for name, value in expected.items())
                and identities[:1] == [str(enrollment / "admin")]
                and config.get("stricthostkeychecking") in ("true", "yes")):
            hosts.append(host)
    return hosts


def project_url(host, folder):
    if (not folder.startswith(("/", "~/")) or ".." in folder.split("/")
            or any(ord(char) < 32 or ord(char) == 127 for char in folder)):
        raise ValueError("Enter an absolute path or a path starting with ~/ without parent components.")
    path = "/" + folder if folder.startswith("~/") else folder
    return f"ssh://{host}{quote(path, safe='/~')}"


def last_folder(directory, host):
    try:
        return (directory / host).read_text()
    except (OSError, UnicodeError):
        return ""


def remember(directory, host, folder):
    dotfiles_paths.private_dir(directory)
    with tempfile.NamedTemporaryFile(mode="w", dir=directory, delete=False) as pending:
        temporary = Path(pending.name)
        try:
            pending.write(folder)
            pending.close()
            temporary.replace(directory / host)
        finally:
            temporary.unlink(missing_ok=True)


def main(args):
    enrollment = dotfiles_paths.config_dir() / "enrollment"
    history = dotfiles_paths.state_dir() / "quickshell/zed-folders"
    executable = editor()
    if args == ["list"]:
        try:
            hosts = destinations(enrollment)
        except (OSError, ValueError, subprocess.SubprocessError):
            hosts = []
        print(json.dumps({"zed": executable is not None, "hosts": hosts,
                          "folders": {host: last_folder(history, host) for host in hosts}}))
        return
    if len(args) != 3 or args[0] != "open":
        raise ValueError("Expected list or open HOST FOLDER.")
    _, host, folder = args
    if not executable:
        raise ValueError("Zed is unavailable.")
    if host not in destinations(enrollment):
        raise ValueError("This SSH destination is no longer authorized or its alias is unavailable.")
    url = project_url(host, folder)
    if subprocess.run([executable, "--new", url], capture_output=True).returncode:
        raise ValueError("Zed could not open the remote project.")
    remember(history, host, folder)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except ValueError as error:
        sys.exit(str(error))
    except (OSError, subprocess.SubprocessError):
        sys.exit("The remote project could not be opened or its folder could not be saved.")

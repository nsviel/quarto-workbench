"""Which shell a terminal tab starts. Stand-ins for the shells and for the account database."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

LAUNCHER = Path(__file__).resolve().parents[1] / "src/terminal/user-shell.sh"


class UserShell(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def program(self, name, body, mode=0o755):
        path = self.root / name
        path.parent.mkdir(exist_ok=True)
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(mode)
        return str(path)

    def shell(self, name, mode=0o755):
        return self.program(name, 'printf "%s|%s|%s\\n" "$0" "$*" "$SHELL"\n', mode)

    def start(self, configured, login, typed=""):
        self.program("bin/getent", f'echo "user:x:1000:1000::/home/user:{login}"\n')
        environment = {"PATH": f"{self.root / 'bin'}:/usr/bin:/bin", "HOME": str(self.root)}
        if configured is not None:
            environment["SHELL"] = configured
        done = subprocess.run(["/bin/sh", LAUNCHER], env=environment, input=typed, capture_output=True,
                              text=True, timeout=10, check=True)
        return done.stdout.strip()

    def test_the_configured_shell_comes_first(self):
        chosen, login = self.shell("chosen"), self.shell("login")
        self.assertEqual(self.start(chosen, login), f"{chosen}|-i|{chosen}")

    def test_an_unusable_setting_gives_the_login_shell(self):
        login = self.shell("login")
        for configured in (None, "", "chosen", str(self.root / "missing"), str(self.root),
                           self.shell("plain", 0o644), self.shell("nologin"), "/usr/bin/false"):
            with self.subTest(configured=configured):
                self.assertEqual(self.start(configured, login), f"{login}|-i|{login}")

    def test_without_either_the_system_shell(self):
        for login in ("", "/usr/bin/nologin", str(self.root / "missing")):
            with self.subTest(login=login):
                self.assertEqual(self.start(None, login, 'echo "$SHELL"\n'), "/bin/sh")


if __name__ == "__main__":
    unittest.main()

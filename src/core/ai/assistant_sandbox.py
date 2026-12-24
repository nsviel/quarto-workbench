"""Common Bubblewrap and runtime setup."""

from pathlib import Path
import re
import subprocess

from assistant_protocol import RequestError


def isolation():
    if not Path("/usr/bin/bwrap").is_file():
        raise RequestError("Install Bubblewrap to process documents or use the assistant.")
    return [
        "/usr/bin/bwrap", "--unshare-all", "--unshare-user", "--disable-userns",
        "--die-with-parent", "--clearenv", "--proc", "/proc", "--dev", "/dev",
        "--tmpfs", "/tmp", "--setenv", "LANG", "C.UTF-8",
    ]


def runtime_libraries(executables):
    dependencies = set()
    for executable in executables:
        listing = subprocess.check_output(["/usr/bin/ldd", str(executable)], text=True,
                                          env={"PATH": "/usr/bin", "LC_ALL": "C"}, timeout=3)
        dependencies.update(re.findall(r"(?m)(?:=>\s+|^\s*)(/\S+) \(", listing))
        dependencies.update(re.findall(r"(?m)^\s*(/\S+)\s+=>", listing))
    return [part for path in sorted(dependencies) for part in ("--ro-bind", path, path)]




def isolated_python(runtime, script):
    """Mount only Python, its standard library and the specified entry point."""
    import sys

    python = Path(sys.executable).resolve()
    library = Path(sys.base_prefix) / "lib" / f"python{sys.version_info.major}.{sys.version_info.minor}"
    command = ["--ro-bind", str(library), str(library)]
    if (library / "site-packages").is_dir():
        command += ["--tmpfs", str(library / "site-packages")]
    return (command + runtime_libraries([*runtime, python, *sorted((library / "lib-dynload").glob("*.so"))])
            + ["--ro-bind", str(python), "/usr/bin/python3", "--ro-bind", str(script[0]), script[1]])


def bounded_command(command, data, *, cap, timeout, label, recovery, password_error=None):
    """Transfer local decoder input and capture bounded output without named files."""
    import signal
    import tempfile

    limits = ["/usr/bin/prlimit", f"--fsize={cap + 1}", "--as=1073741824", "--core=0", "--"]
    try:
        with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as errors:
            result = subprocess.run(limits + command, input=data, stdout=output, stderr=errors,
                                    timeout=timeout, env={"PATH": "/usr/bin", "LANG": "C.UTF-8"})
            errors.seek(0)
            diagnostic = errors.read(4096).lower()
            if password_error and b"incorrect password" in diagnostic:
                raise RequestError(password_error)
            if b"bwrap:" in diagnostic:
                raise RequestError("The local document sandbox could not start. Check Bubblewrap and namespace support.")
            if output.tell() > cap or result.returncode == -signal.SIGXFSZ:
                raise RequestError(f"{label} exceeded its output limit. {recovery}")
            if result.returncode:
                raise RequestError(f"{label} could not process this document. {recovery}")
            output.seek(0)
            return output.read()
    except subprocess.TimeoutExpired:
        raise RequestError(f"{label} timed out. {recovery}") from None
    except (OSError, subprocess.SubprocessError):
        raise RequestError(f"Could not run isolated {label}. Check the local document tools.") from None

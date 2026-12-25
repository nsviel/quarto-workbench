"""One-request HTTPS CONNECT relay. TLS terminates only at the provider."""

import json
import selectors
import socket
import socketserver
import sys
import threading

PROXY_PORT = 18888


def relay(left, right):
    with selectors.DefaultSelector() as selector:
        selector.register(left, selectors.EVENT_READ, right)
        selector.register(right, selectors.EVENT_READ, left)
        while events := selector.select(timeout=45):
            for key, _ in events:
                data = key.fileobj.recv(65536)
                if not data:
                    return
                key.data.sendall(data)


class Connect(socketserver.StreamRequestHandler):
    def handle(self):
        client = self.connection
        client.settimeout(8)
        line = self.rfile.readline(512).split()
        if (len(line) != 3 or line[0] != b"CONNECT" or line[1] not in self.server.hosts
                or line[2] not in (b"HTTP/1.0", b"HTTP/1.1")):
            client.sendall(b"HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n")
            return
        for _ in range(32):
            header = self.rfile.readline(1024)
            if header == b"\r\n":
                break
            if not header.endswith(b"\r\n"):
                return
        else:
            return

        host = line[1].decode("ascii").split(":")[0]
        try:
            with socket.create_connection((host, 443), timeout=10) as upstream:
                client.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                client.settimeout(45)
                upstream.settimeout(45)
                relay(client, upstream)
        except OSError:
            return


class ProviderProxy(socketserver.ThreadingUnixStreamServer):
    daemon_threads = True
    block_on_close = False

    def handle_error(self, *_):
        # Never echo HTTP headers or request data.
        pass


class Forward(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            with socket.socket(socket.AF_UNIX) as upstream:
                upstream.settimeout(45)
                upstream.connect("/provider.sock")
                self.request.settimeout(45)
                relay(self.request, upstream)
        except OSError:
            return


def isolated_main(argv):
    import os
    from pathlib import Path
    import subprocess

    class LocalProxy(socketserver.ThreadingTCPServer):
        daemon_threads = True

    with LocalProxy(("127.0.0.1", PROXY_PORT), Forward) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        if argv[:1] == ["--probe"]:
            assert not any(Path(path).exists() for path in (
                "/home/fixture", "/root", "/host-repo", "/run/user", "/etc/passwd",
                "/usr/bin/sh", "/credentials/secret", "/config/config.toml", *argv[3:],
            ))
            assert all(key not in os.environ for key in
                       ("OPENAI_API_KEY", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"))
            assert Path("/work/schema.json").is_file()
            assert Path(argv[1]).is_file()
            try:
                with open(argv[1], "ab"):
                    raise RuntimeError("The credential is writable")
            except OSError:
                pass
            try:
                socket.create_connection(("1.1.1.1", 443), timeout=1).close()
            except OSError:
                pass
            else:
                raise RuntimeError("Direct networking is available")
            for host in ("example.com:443", argv[2]):
                with socket.create_connection(("127.0.0.1", PROXY_PORT), timeout=2) as client:
                    client.sendall(f"CONNECT {host} HTTP/1.1\r\n\r\n".encode("ascii"))
                    assert client.recv(128).startswith(b"HTTP/1.1 403")
            print("Confinement OK", flush=True)
            return 0
        os.environ["HTTPS_PROXY"] = f"http://127.0.0.1:{PROXY_PORT}"
        if argv[:1] == ["--verify-auth"]:
            check = json.loads(argv[1])
            argv = argv[2:]
            try:
                status = subprocess.run(check["command"], capture_output=True, timeout=8)
                auth = json.loads(status.stdout)
                if status.returncode or any(auth.get(key) != value
                                            for key, value in check["expected"].items()):
                    raise ValueError
            except (ValueError, AttributeError, subprocess.SubprocessError):
                print(json.dumps({"type": "result", "subtype": "error", "is_error": True,
                                  "result": "authentication required"}), flush=True)
                return 1
        if argv[:1] == ["--rpc"]:
            return subprocess.call(argv[1:])
        with open("/work/prompt", "rb") as prompt:
            return subprocess.call(argv, stdin=prompt)


if __name__ == "__main__":
    sys.exit(isolated_main(sys.argv[1:]))

"""Local hosts that answer badly in set ways, in a process of their own, so the client's polls
of a frame cannot hold them up."""
import argparse
import contextlib
import gzip
import json
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import threading

BODY = b'{"word": "picture"}'


def head(status="200 OK", *fields):
    return "".join(f"{line}\r\n" for line in ("HTTP/1.1 " + status, *fields, "")).encode()


def sized(body, status="200 OK", *fields):
    return head(status, f"Content-Length: {len(body)}", "Connection: close", *fields) + body


def chunked(*parts, end=b"0\r\n\r\n"):
    return head("200 OK", "Transfer-Encoding: chunked", "Connection: close") \
        + b"".join(f"{len(p):x}\r\n".encode() + p + b"\r\n" for p in parts) + end


REPLIES = {
    "/ok": sized(BODY, "200 OK", "Content-Type: Application/JSON; charset=utf-8"),
    "/chunked": chunked(BODY[:5], BODY[5:]),
    "/eof": head("200 OK", "Connection: close") + BODY,
    "/empty": sized(b""),
    "/no-content": sized(b"", "204 No Content"),
    "/moved": sized(b"", "301 Moved Permanently", "Location: /ok"),
    "/found": sized(b"elsewhere", "302 Found", "Location: /ok"),
    "/kept": sized(b"", "308 Permanent Redirect", "Location: /ok"),
    "/missing": sized(b"no", "404 Not Found"),
    "/gone": sized(b"no", "410 Gone"),
    "/broken": sized(b"no", "500 Internal Server Error"),
    "/big": sized(b"x" * 200),
    "/big-error": sized(b"x" * 200, "503 Service Unavailable"),
    "/big-chunked": chunked(b"x" * 60, b"x" * 60),
    "/big-eof": head("200 OK", "Connection: close") + b"x" * 200,
    "/gzip": sized(gzip.compress(BODY, mtime=0), "200 OK", "Content-Encoding: gzip"),
    # The host closes before the reply is whole.
    "/close-before": b"",
    "/close-headers": b"HTTP/1.1 200 OK\r\nContent-Le",
    "/close-body": head("200 OK", "Content-Length: 100") + b"{",
    "/close-chunked": chunked(BODY, end=b""),
}
# The host keeps the connection and says nothing more.
STALLS = {
    "/stall-before": b"",
    "/stall-headers": b"HTTP/1.1 200 OK\r\nContent-Le",
    "/stall-body": head("200 OK", "Content-Length: 100") + b"{",
}


class Host:
    """One listener. Without a certificate it speaks plain HTTP. `stall` answers every request
    with that stall, and `silent` never answers the TLS handshake."""

    def __init__(self, cert=None, key=None, *, stall=None, silent=False, family=socket.AF_INET):
        self.context = None
        if cert:
            self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            self.context.load_cert_chain(cert, key)
        self.stall, self.silent, self.held = stall, silent, []
        self.listener = socket.socket(family)
        self.listener.bind(("::1" if family == socket.AF_INET6 else "127.0.0.1", 0))
        self.listener.listen(64)
        self.port = self.listener.getsockname()[1]
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        with contextlib.suppress(OSError):
            while True:
                connection, _ = self.listener.accept()
                if self.silent:
                    self.held.append(connection)
                else:
                    threading.Thread(target=self.answer, args=(connection,), daemon=True).start()

    def answer(self, connection):
        with contextlib.suppress(OSError), connection:
            if self.context:
                connection = self.context.wrap_socket(connection, server_side=True)
            connection.settimeout(60)
            request = b""
            while b"\r\n\r\n" not in request:
                part = connection.recv(4096)
                if not part:
                    return
                request += part
            path = request.split()[1].decode().split("?")[0]
            stall = self.stall or (path if path in STALLS else None)
            if stall:
                connection.sendall(STALLS[stall])
                while connection.recv(4096):
                    pass
                return
            connection.sendall(sized(request) if path == "/request" else REPLIES[path])
            connection.settimeout(5)
            if path in ("/eof", "/big-eof") and self.context:
                # Without a close_notify a body without a length counts as cut off.
                connection.unwrap().close()
                return
            if path in ("/eof", "/big-eof") or path.startswith("/close-"):
                connection.shutdown(socket.SHUT_WR)
            # Otherwise the client closes first: the engine drops what it has not read of a
            # TLS reply once it sees the connection end. A plain close with data unread would
            # reset the connection.
            while socket.socket.recv(connection, 4096):
                pass


def run(editor, out):
    project, key = out / "project", out / "key.pem"
    trusted = Host(project / "test.crt", key)
    origins = {
        "https": f"https://127.0.0.1:{trusted.port}",
        "name": f"https://localhost:{trusted.port}",
        # Written out, since the engine takes no host of under four characters.
        "ipv6": f"https://[0:0:0:0:0:0:0:1]:{Host(project / 'test.crt', key, family=socket.AF_INET6).port}",
        "http": f"http://127.0.0.1:{Host().port}",
        "untrusted": f"https://127.0.0.1:{Host(out / 'untrusted.crt', out / 'untrusted.pem').port}",
        "other_name": f"https://127.0.0.1:{Host(out / 'other.crt', key).port}",
        "unresolved": "https://no-such-host.invalid:13337",
    }
    with socket.socket() as unused:
        unused.bind(("127.0.0.1", 0))
        origins["refused"] = f"https://127.0.0.1:{unused.getsockname()[1]}"
    stalls = {name[len("/stall-"):]: f"https://127.0.0.1:{Host(project / 'test.crt', key, stall=name).port}"
              for name in STALLS}
    stalls["handshake"] = f"https://127.0.0.1:{Host(silent=True).port}"
    result = subprocess.run(
        ["timeout", "100", editor, "--headless", "--path", project, "--max-fps", "60", "-s",
         "res://session_download_test.gd", "--", json.dumps(dict(origins=origins, stalls=stalls))],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(result.stdout, end="")
    return result.returncode == 0 and "SCRIPT ERROR:" not in result.stdout


parser = argparse.ArgumentParser()
parser.add_argument("editor")
parser.add_argument("out", type=Path)
args = parser.parse_args()
sys.exit(0 if run(args.editor, args.out) else 1)

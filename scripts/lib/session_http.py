"""Fixture probes and traffic checks shared by the session runners."""
from contextlib import contextmanager, suppress
from http.client import HTTPConnection, HTTPSConnection
from ipaddress import ip_address, ip_network
import json
from select import select
import socket
from socketserver import BaseRequestHandler, ThreadingTCPServer
import ssl
import subprocess
from threading import Thread


def _relay(client, host):
    peers = {client: host, host: client}
    while peers:
        ready, _, _ = select(list(peers), [], [], 15)
        if not ready:
            raise TimeoutError("Idle native HTTP connection")
        for source in ready:
            chunk = source.recv(65536)
            if chunk:
                peers[source].sendall(chunk)
            else:
                # Propagate EOF while allowing any final response to flow back.
                peer = peers.pop(source)
                with suppress(OSError):  # The peer may have already disconnected.
                    peer.shutdown(socket.SHUT_WR)


@contextmanager
def native_http(port, *, profile, relay=True):
    """Observe only the native client. The fixture accepts TLS on the same port."""
    tls = []
    records = []
    failures = []

    class Forward(BaseRequestHandler):
        def handle(self):
            client = self.request
            client.settimeout(5)
            try:
                data = client.recv(65536)
                if not data:
                    return
                if data[:1] == b"\x16":
                    tls.append(self.client_address)
                    return
                # The fixture serves one request per connection or upgrades it to a socket.
                while b"\r\n\r\n" not in data:
                    chunk = client.recv(65536)
                    if not chunk:
                        return
                    data += chunk
                lines = data.partition(b"\r\n\r\n")[0].decode("latin1").split("\r\n")
                hosts = [line.partition(":")[2].strip() for line in lines[1:] if line.lower().startswith("host:")]
                records.append((lines[0], hosts))
                with socket.create_connection(("127.0.0.1", port), timeout=5) as host:
                    host.sendall(data)
                    _relay(client, host)
            except (BrokenPipeError, ConnectionResetError):
                # Suspending the client can cancel an in-flight offer.
                return
            except OSError as error:
                failures.append(error)

    with ThreadingTCPServer(("127.0.0.1", 0), Forward) as server:
        authority = "127.0.0.1:" + str(server.server_address[1])
        worker = Thread(target=server.serve_forever)
        worker.start()
        try:
            yield "http://" + authority
        finally:
            server.shutdown()
            worker.join()
    # Closing the server joins the connection handlers before inspecting their observations.
    if tls:
        raise ValueError(f"{len(tls)} TLS attempt(s) on native HTTP")
    if failures:
        raise failures[0]
    paths = set()
    for line, hosts in records:
        if hosts != [authority]:
            raise ValueError("Unexpected native HTTP Host")
        method, target, version = line.split()
        if method != "GET" or not target.startswith("/") or version != "HTTP/1.1":
            raise ValueError("Unexpected native HTTP request line")
        paths.add(target.partition("?")[0])
    required = {"/client/session/offer.json", "/client/session/control"}
    if profile:
        required.add("/client/session/profile.json")
    if required - paths:
        raise ValueError(f"Missing native HTTP requests: {required - paths}")
    streamed = {path for path in paths if path.startswith("/render-stream/")}
    if relay and not any(path.endswith("/ws") for path in streamed):
        raise ValueError("Missing native HTTP relay socket")
    if not relay and streamed:
        raise ValueError(f"Unexpected native HTTP relay requests: {streamed}")


def check_key_edges(transcript, key, expected):
    actions = (json.loads(line.removeprefix("session delivered ")) for line in transcript.splitlines()
               if line.startswith("session delivered "))
    edges = [action["pressed"] for action in actions if action["kind"] == "key" and action["key"] == key]
    if edges != expected:
        raise ValueError(f"Expected {key} edges {expected}, got {edges}")


def lan_address():
    networks = [ip_network(cidr) for cidr in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
    interfaces = json.loads(subprocess.check_output(["ip", "-j", "-4", "addr", "show", "up"]))
    for interface in interfaces:
        if "LOOPBACK" in interface["flags"] or interface["operstate"] == "DOWN":
            continue
        for info in interface["addr_info"]:
            address = ip_address(info["local"])
            if any(address in network for network in networks):
                return str(address)
    raise SystemExit("Web HTTP requires an up interface with a private non-loopback IPv4 address "
                     "(10/8, 172.16/12 or 192.168/16)")


def check_offer(raw, *, secure, profile):
    layers = [item["layer"] for item in json.loads(raw)["layers"]]
    if not secure and "A" in layers:
        raise ValueError("HTTP offer includes A")
    expected = ["C", "B"] if profile else ["C"]
    if secure and profile:
        expected.append("A")
    if layers != expected:
        raise ValueError(f"Unexpected offer layers {layers}")


def probe_offers(port, cert, *, profile):
    # Both requests go to the same loopback listener. No redirects or environment proxies.
    for secure in (False, True):
        connection = (HTTPSConnection("localhost", port, timeout=5, context=ssl.create_default_context(cafile=cert))
                      if secure else HTTPConnection("127.0.0.1", port, timeout=5))
        try:
            connection.request("GET", "/client/session/offer.json")
            response = connection.getresponse()
            if response.status != 200:
                raise ValueError(f"Offer returned {response.status}")
            check_offer(response.read(), secure=secure, profile=profile)
        finally:
            connection.close()


def requests(host, read):
    host.stdin.write("requests\n")
    host.stdin.flush()
    match = read(r"^session requests offer=(\d+) profile=(\d+) predictor=(\d+) control=(\d+) relay=(\d+)$")
    return dict(zip(("offer", "profile", "predictor", "control", "relay"), map(int, match.groups())))


def before_join(host, read, client, controls):
    counts = requests(host, read)
    if counts["control"] != controls or counts["predictor"]:
        raise RuntimeError(f"Unexpected requests before Join: {counts}")
    # Release the button driver only once the host has answered.
    client.stdin.write("J\n")
    client.stdin.flush()


if __name__ == "__main__":
    print(lan_address())

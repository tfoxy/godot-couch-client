# The shell must see the closing brace before it can start any of the change.
{
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
printf 'changing\n'
exec /usr/bin/env -i PATH="$PATH" LC_ALL=C /usr/bin/python3 -I -S - "$@" <<'PY'
from ipaddress import ip_network
from os.path import exists
import re
import subprocess
import sys
import time

UFW = "/usr/sbin/ufw" if exists("/usr/sbin/ufw") else "/usr/bin/ufw"
FIREWALL = "/usr/bin/firewall-cmd"
RANGES = tuple(map(ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")))
# Leave time to signal "reading" before the parent's 45-second CHANGE_WAIT expires.
deadline = time.monotonic() + 40


def run(*args):
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise subprocess.TimeoutExpired(args, remaining)
    return subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, timeout=remaining,
                          check=True, encoding="utf-8").stdout.strip()


def reading(verdict=None):
    global deadline
    print("reading", flush=True)
    deadline = time.monotonic() + 30
    return verdict


def missing(needed):
    # Verbose status expands application names to ports and shows IN/OUT/FWD.
    rows = run(UFW, "status", "verbose").splitlines()
    if rows[0] != "Status: active":
        raise ValueError()
    left = needed.copy()
    for row in rows:
        row = row.split("#", 1)[0].strip()
        match = re.fullmatch(r"(.+?)\s+(ALLOW|DENY|REJECT|LIMIT) IN\s+(.+)", row)
        if not match or "(v6)" in row:
            continue
        dest, action, source = match.groups()
        source = source.split(" (", 1)[0].rstrip()
        # A protocol can follow a source address or its numeric prefix length.
        source, source_proto = re.fullmatch(r"(.+?)(?:/([A-Za-z]+))?", source).groups()
        if source_proto not in (None, "tcp", "udp"):
            continue
        addr = source.split()[0]
        field = dest.split(" (")[0].split(" on ")[0]
        # Explicit IPv6 addresses can lack the (v6) marker. Each numeric port
        # range has at most one colon, even in a comma-separated list.
        if any(item.count(":") > 1 for word in [addr, field.split()[0]] for item in word.split(",")):
            continue
        network = ip_network(addr, strict=False) if "." in addr else ip_network("0.0.0.0/0")
        # A restricted allow cannot establish reachability for the whole range.
        if action == "ALLOW" and (" on " in dest or " " in field or "." in field
                                  or source not in ("Anywhere", str(network))):
            continue
        spec = field.split()[-1]
        ports, _, proto = spec.partition("/")
        if "." in ports or ports == "Anywhere":
            ports = "1:65535"
            # For an address the first slash can also introduce a prefix length.
            proto = proto.split("/")[-1]
            if proto.isdigit():
                proto = ""
        proto = proto or source_proto
        for item in ports.split(","):
            bounds = item.split(":")
            for key in needed:
                private, protocol, number = key
                if (not proto or proto == protocol) and int(bounds[0]) <= number <= int(bounds[-1]):
                    if action != "ALLOW" and network.overlaps(private):
                        return None
                    if action == "ALLOW" and private.subnet_of(network):
                        left.discard(key)
    return left


def ufw(ports):
    needed = {(source, proto, port) for source in RANGES for proto, port in ports}
    left = missing(needed)
    if left is None:
        return reading("not_allowed")
    try:
        for source in RANGES:
            for proto in ("tcp", "udp"):
                numbers = sorted(n for s, p, n in left if s == source and p == proto)
                for i in range(0, len(numbers), 15):
                    run(UFW, "allow", "proto", proto, "from", str(source), "to", "any", "port",
                        ",".join(map(str, numbers[i:i+15])), "comment", "Couch host")
    except subprocess.SubprocessError:
        pass
    reading()
    return "allowed" if missing(needed) == set() else "not_allowed"


def firewalld(zone, ports):
    # Recheck policy after the password prompt. New versions omit lockdown.
    flags = ["--query-panic"]
    if "--query-lockdown" in run(FIREWALL, "--help"):
        flags.append("--query-lockdown")
    for flag in flags:
        try:
            if run(FIREWALL, flag) == "yes":
                return reading("managed")
            raise ValueError()
        except subprocess.CalledProcessError as error:
            if error.returncode != 1 or error.stdout.strip() != "no":
                raise
    wanted = {f'rule family="ipv4" source address="{source}" port port="{port}" protocol="{proto}" accept'
              for source in RANGES for proto, port in ports}
    commands = [(FIREWALL, "--zone=" + zone, *scope) for scope in [("--permanent",), ()]]

    def absent(cmd):
        return wanted.difference(run(*cmd, "--list-rich-rules").splitlines())

    # Read both scopes before adding anything. A zone can exist in just one.
    changes = [(cmd, absent(cmd)) for cmd in commands]
    try:
        for cmd, rules in changes:
            if rules:
                run(*cmd, *("--add-rich-rule=" + rule for rule in sorted(rules)))
    except subprocess.SubprocessError:
        pass
    reading()
    return "not_allowed" if any(absent(cmd) for cmd in commands) else "allowed"


def main(label, system, *args):
    if label != "allow-local-players" or system not in ("ufw", "firewalld"):
        raise ValueError()
    if system == "firewalld":
        zone, *args = args
        if not re.fullmatch("[A-Za-z0-9_-]{1,64}", zone):
            raise ValueError()
    if not 1 <= len(args) <= 129 or not all(
            re.fullmatch("[1-9][0-9]{0,4}", n) and int(n) <= 65535 for n in args):
        raise ValueError()
    ports = {("tcp", int(args[0]))} | {("udp", int(n)) for n in args}
    return ufw(ports) if system == "ufw" else firewalld(zone, ports)


try:
    print(main(*sys.argv[1:]))
except (ValueError, TypeError, IndexError, OSError, subprocess.SubprocessError):
    print("unknown")
PY
}

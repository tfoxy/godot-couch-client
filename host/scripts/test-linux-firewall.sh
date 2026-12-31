#!/usr/bin/env bash
# Real firewall tests. Supply locally installed Arch/ufw and Fedora/firewalld
# images by immutable digest. Nothing is installed or pulled by this test.
# Build them once, and take each digest from `docker images --digests`:
#   docker build -t arch-ufw - < host/scripts/firewall-images/arch-ufw.Dockerfile
#   docker build -t fedora-firewalld - < host/scripts/firewall-images/fedora-firewalld.Dockerfile
set -euo pipefail
host="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
repo="$(dirname "$host")"

if ! command -v docker >/dev/null || ! docker info >/dev/null 2>&1; then
  echo "Linux firewall tests require Docker and a running daemon. No legs ran." >&2
  exit 2
fi
for key in ARCH_UFW_IMAGE FEDORA_FIREWALLD_IMAGE; do
  image="${!key:-}"
  if [[ ! $image =~ ^[a-z0-9./:_-]+@sha256:[0-9a-f]{64}$ ]] ||
      ! docker image inspect "$image" >/dev/null 2>&1; then
    echo "Set $key to a locally installed image pinned by digest (name@sha256:...). No legs ran." >&2
    exit 2
  fi
done
if [[ ${COUCH_FIREWALL_TEST:-} != 1 ]]; then
  COUCH_FIREWALL_TEST=1 exec "$repo/scripts/heavy.sh" linux-firewall -- bash "$host/scripts/test-linux-firewall.sh"
fi
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$repo/.local/cache/cargo-host}"
cargo build --offline --locked --manifest-path "$host/Cargo.toml" -p couch-host-core --example firewall-check

server= peer= network=
cleanup() {
  if [[ -n $server ]]; then docker rm -f "$server" >/dev/null; server=; fi
  if [[ -n $peer ]]; then docker rm -f "$peer" >/dev/null; peer=; fi
  if [[ -n $network ]]; then docker network rm "$network" >/dev/null; network=; fi
}

# Each container has its own network namespace. Only the internal bridge
# joins them. The peer has an address in each range plus a non-private one.
start() {
  docker run --pull=never --detach --network "$network" --cap-add NET_ADMIN \
    --user 0 --entrypoint /bin/sh "$1" -c 'exec sleep infinity'
}

probe() {
  docker exec -i "$peer" python3 -I - "$1" "$kind" "$mode" <<'PY'
import errno
import socket
import sys

phase, firewall, mode = sys.argv[1:]
for src in ["10.222.1.2", "172.30.1.2", "192.168.222.2", "198.51.100.2"]:
    for kind in (socket.SOCK_STREAM, socket.SOCK_DGRAM):
        dest = (src[:-1] + "1", 13337)
        with socket.socket(socket.AF_INET, kind) as sock:
            sock.settimeout(1)
            sock.bind((src, 0))
            reached = False
            try:
                sock.connect(dest)
                sock.sendall(b"hello")
                reached = sock.recv(64) == b"firewall-check\n"
            except TimeoutError:
                pass
            except OSError as exc:
                # A firewalld reject can send ICMP host-prohibited.
                if exc.errno not in (errno.ECONNREFUSED, errno.ECONNRESET, errno.EHOSTUNREACH, errno.EACCES):
                    raise
        if mode == "command":
            allowed = firewall == "firewalld" or src == "10.222.1.2"
        else:
            allowed = src != "198.51.100.2"
        expected = phase == "unfiltered" or (phase == "after" and allowed)
        if reached != expected:
            sys.exit(f"{firewall} {mode} {src} {kind.name} {sys.argv[1]} reached={reached}, expected={expected}")
        print(firewall, mode, src, kind.name, sys.argv[1], "reachable" if reached else "blocked")
PY
}

leg() {
  local kind=$1 image=$2 mode=$3 prefix zone="" before=suspected run line
  echo "Testing $kind $mode in $image"
  network="$(docker network create --internal "couch-firewall-$$-$kind-$mode")"
  server="$(start "$image")"
  peer="$(start "$image")"
  docker cp "$CARGO_TARGET_DIR/debug/examples/firewall-check" "$server:/firewall-check"
  for prefix in 10.222.1 172.30.1 192.168.222 198.51.100; do
    docker exec "$server" ip addr add "$prefix.1/24" dev eth0
    docker exec "$peer" ip addr add "$prefix.2/24" dev eth0
  done
  docker exec "$server" mkfifo /tmp/ready
  docker exec -d "$server" /bin/sh -c '
    /firewall-check serve --port 13337 |
      { head -n1 >/tmp/ready; cat >/tmp/traffic; }'
  docker exec "$server" timeout 10 cat /tmp/ready | grep '"port":13337'
  probe unfiltered
  if [[ $kind == ufw ]]; then
    docker exec "$server" ufw default deny incoming
    docker exec "$server" ufw --force enable
  else
    zone=block
    before=not_allowed
    docker exec "$server" mkdir -p /run/dbus
    docker exec "$server" dbus-uuidgen --ensure
    docker exec "$server" dbus-daemon --system --fork --nopidfile
    docker exec -d "$server" firewalld --nofork --nopid
    docker exec "$server" gdbus wait --system --timeout 30 org.fedoraproject.FirewallD1
    docker exec "$server" firewall-cmd --zone="$zone" --change-interface=eth0
  fi

  local options=(--program /firewall-check --port 13337 --address 10.222.1.1)
  docker exec "$server" /firewall-check read "${options[@]}" | grep -q "\"verdict\":\"$before\""
  line="$(docker exec "$server" /firewall-check state "${options[@]}" | python3 -c '
import json,sys
state = json.load(sys.stdin)
assert state["system"] == sys.argv[1] and state["verdict"] == sys.argv[2] and state["command"]
print(state["command"])
' "$kind" "$before")"
  probe before
  if [[ $mode == command ]]; then
    echo "$kind $line"
    docker exec "$server" /bin/sh -c "${line//sudo /}"
  else
    local args=(allow-local-players "$kind")
    if [[ -n $zone ]]; then args+=("$zone"); fi
    for run in first repeat; do
      echo "$kind $run"
      docker exec -i "$server" /bin/sh -s -- "${args[@]}" 13337 13338 13339 \
        < "$host/core/src/firewall/linux/apply.sh" | grep -x allowed
    done
  fi
  probe after
  local after=suspected
  if [[ $kind == firewalld ]]; then after=allowed; fi
  docker exec "$server" /firewall-check read "${options[@]}" | grep -q "\"verdict\":\"$after\""
  cleanup
}

# Each background shell owns its two containers and bridge. Start from an
# empty firewall again for the terminal alternative.
both_modes() {
  trap cleanup EXIT
  leg "$1" "$2" script
  leg "$1" "$2" command
}
both_modes ufw "$ARCH_UFW_IMAGE" &
arch=$!
both_modes firewalld "$FEDORA_FIREWALLD_IMAGE" &
fedora=$!
status=0
wait "$arch" || status=1
wait "$fedora" || status=1
if ((status)); then exit 1; fi
echo "Linux firewall tests: 2 legs passed, 96 connection checks passed"

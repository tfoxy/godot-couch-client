#!/usr/bin/python3 -I
import json
import signal
import sys
from pathlib import Path

root = Path(__file__).parent
args = sys.argv[1:]
tool = Path(sys.argv[0]).name
store = root / 'store'
state = json.loads(store.read_text()) if store.exists() else {}
assert sys.stdin.read() == ""
if (root / 'fail').exists() and (root / 'fail').read_text() in " ".join(args):
    sys.exit(2)

if tool == 'ufw':
    rules = state.setdefault("ufw", [])
    if args == ["status", "verbose"]:
        print("Status: active\n\nTo                         Action      From")
        print("--                         ------      ----")
        if (root / "rows").exists():
            print((root / "rows").read_text())
        for proto, source, ports in rules:
            print(f"{ports}/{proto}  ALLOW IN    {source}  # Couch host")
    else:
        assert args[:2] == ["allow", "proto"] and args[3] == "from"
        assert args[5:8] == ["to", "any", "port"] and args[9:] == ["comment", "Couch host"]
        assert len(args[8].split(",")) <= 15
        rules.append([args[2], args[4], args[8]])
else:
    assert tool == "firewall-cmd"
    if args == ["--query-panic"] or args == ["--query-lockdown"]:
        if (root / args[0]).exists():
            print("yes")
            sys.exit()
        print("no")
        sys.exit(1)
    if args == ["--help"]:
        print("--query-panic --query-lockdown")
        sys.exit()
    zone = next(a for a in args if a.startswith("--zone="))
    if zone == "--zone=missing":
        sys.exit(112)
    scope = 'permanent' if '--permanent' in args else 'runtime'
    rules = state.setdefault(scope + zone, [])
    for arg in args:
        if arg == "--list-rich-rules":
            print(*rules, sep='\n')
        elif arg.startswith("--add-rich-rule="):
            rules.append(arg.split("=", 1)[1])
        else:
            assert arg in [zone, "--permanent"]
store.write_text(json.dumps(state, sort_keys=True))
hang = root / "hang"
if hang.exists() and hang.read_text() in " ".join(args):
    hang.rename(root / "hung")
    signal.pause()

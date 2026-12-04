#!/usr/bin/env python3
"""Print every VPN this machine knows about, with its live state, as one JSON
document on stdout. Two backends:

  nm       every NetworkManager VPN profile (OpenVPN, WireGuard, OpenConnect,
           IPsec, ... -- anything of type "vpn" or "wireguard")
  netbird  each NetBird profile, when the netbird CLI is installed

    {"available": true, "connections": [
      {"backend": "nm", "name": "nowhow", "uuid": "...", "kind": "openvpn",
       "state": "activated", "address": "192.168.101.104/24", "lastUsed": 1795770711},
      {"backend": "netbird", "name": "default", "uuid": "netbird:default",
       "kind": "netbird", "state": "needsLogin", "address": "", "peers": [0, 0]}
    ]}

state is one of activated, activating, deactivating, deactivated, needsLogin.
Read-only: the panel connects and disconnects via nmcli / netbird itself.
"""

import json
import shutil
import subprocess
import sys

MAX_CONNECTIONS = 64
MAX_TEXT = 128

# NetworkManager connection types that are VPNs. "vpn" covers every VPN
# plugin (openvpn, openconnect, vpnc, strongswan, l2tp, pptp, fortisslvpn,
# ...); "wireguard" is built into NetworkManager itself.
VPN_TYPES = {"vpn", "wireguard"}


def split_terse(line):
    """Split one line of `nmcli -t -e yes` output on unescaped colons."""
    fields, current, escaped = [], [], False
    for ch in line:
        if escaped:
            current.append(ch)
            escaped = False
        elif ch == "\\":
            escaped = True
        elif ch == ":":
            fields.append("".join(current))
            current = []
        else:
            current.append(ch)
    fields.append("".join(current))
    return fields


def run(*args):
    try:
        result = subprocess.run(
            list(args), capture_output=True, text=True, timeout=10, check=False
        )
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return result.stdout if result.returncode == 0 else ""


def nmcli(*args):
    return run("nmcli", *args)


def kind_for(conn_type, uuid):
    if conn_type == "wireguard":
        return "wireguard"
    service = nmcli("-g", "vpn.service-type", "connection", "show", "uuid", uuid).strip()
    # org.freedesktop.NetworkManager.openvpn -> openvpn
    kind = service.rsplit(".", 1)[-1] if service else "vpn"
    return kind[:32] or "vpn"


def address_for(uuid):
    out = nmcli("-g", "IP4.ADDRESS", "connection", "show", "uuid", uuid).strip()
    return out.split("|")[0].strip()[:64] if out else ""


def parse_connections(text):
    connections = []
    for line in text.splitlines():
        if not line:
            continue
        fields = split_terse(line)
        if len(fields) < 6:
            continue
        name, uuid, conn_type, device, state, timestamp = fields[:6]
        filename = fields[6] if len(fields) > 6 else ""
        if conn_type not in VPN_TYPES or not uuid:
            continue
        # Profiles under /run are NetworkManager's in-memory mirrors of
        # interfaces it doesn't own (e.g. NetBird's or Tailscale's WireGuard
        # device); those are shown by their own backend, not as NM profiles.
        if filename.startswith("/run/"):
            continue
        try:
            last_used = int(timestamp)
        except ValueError:
            last_used = 0
        connections.append({
            "backend": "nm",
            "name": name[:MAX_TEXT],
            "uuid": uuid[:64],
            "type": conn_type,
            "device": device[:32],
            "state": state[:32] or "deactivated",
            "lastUsed": last_used,
        })
        if len(connections) >= MAX_CONNECTIONS:
            break
    return connections


def nm_connections():
    listing = nmcli(
        "-t", "-e", "yes",
        "-f", "NAME,UUID,TYPE,DEVICE,STATE,TIMESTAMP,FILENAME",
        "connection", "show",
    )
    connections = parse_connections(listing)
    for conn in connections:
        conn["kind"] = kind_for(conn.pop("type"), conn["uuid"])
        conn["address"] = address_for(conn["uuid"]) if conn["state"] == "activated" else ""
    return connections


NETBIRD_STATES = {
    "Connected": "activated",
    "Connecting": "activating",
    "NeedsLogin": "needsLogin",
    "LoginFailed": "needsLogin",
    "SessionExpired": "needsLogin",
}


def parse_netbird_profiles(text):
    """`netbird profile list` prints a NAME / ACTIVE table; '*' marks active."""
    profiles = []
    for line in text.splitlines()[1:]:
        parts = line.split()
        if not parts:
            continue
        profiles.append((parts[0][:MAX_TEXT], len(parts) > 1 and parts[1] == "*"))
    return profiles[:MAX_CONNECTIONS]


def netbird_connections():
    if shutil.which("netbird") is None:
        return []
    try:
        status = json.loads(run("netbird", "status", "--json") or "{}")
    except ValueError:
        status = {}
    daemon = str(status.get("daemonStatus") or "")
    active_profile = str(status.get("profileName") or "")
    peers = status.get("peers") if isinstance(status.get("peers"), dict) else {}

    profiles = parse_netbird_profiles(run("netbird", "profile", "list"))
    if not profiles:
        # Daemon down or old CLI without profiles: still offer one entry.
        profiles = [(active_profile or "default", True)]

    out = []
    for name, selected in profiles:
        is_current = name == active_profile if active_profile else selected
        # NetBird always keeps a "default" profile that cannot be removed.
        # Once the user works with named profiles, an idle default is noise.
        if name == "default" and not is_current and len(profiles) > 1:
            continue
        state = NETBIRD_STATES.get(daemon, "deactivated") if is_current else "deactivated"
        out.append({
            "backend": "netbird",
            "name": name,
            "uuid": "netbird:" + name,
            "kind": "netbird",
            "state": state,
            "address": str(status.get("netbirdIp") or "")[:64] if state == "activated" else "",
            "peers": [int(peers.get("connected") or 0), int(peers.get("total") or 0)]
            if state == "activated" else [0, 0],
            "lastUsed": 0,
        })
    return out


def main():
    have_nm = shutil.which("nmcli") is not None
    connections = nm_connections() if have_nm else []
    connections.sort(key=lambda c: c["name"].lower())
    connections += netbird_connections()
    available = have_nm or shutil.which("netbird") is not None
    print(json.dumps({"available": available, "connections": connections}))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # never leave the panel without a document
        print(json.dumps({"available": True, "connections": [], "error": str(exc)[:MAX_TEXT]}))
        sys.exit(0)

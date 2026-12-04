.pragma library

// Pure helpers for the VPN panel; no QML types, so they can be tested alone.

var KIND_LABELS = {
  openvpn: "OpenVPN",
  wireguard: "WireGuard",
  openconnect: "OpenConnect",
  vpnc: "Cisco VPNC",
  strongswan: "IPsec",
  libreswan: "IPsec",
  l2tp: "L2TP",
  pptp: "PPTP",
  fortisslvpn: "Fortinet SSL",
  sstp: "SSTP",
  netbird: "NetBird"
}

function kindLabel(kind) {
  var k = String(kind || "")
  return KIND_LABELS[k] || (k === "" || k === "vpn" ? "VPN" : k)
}

function parse(text) {
  var doc
  try { doc = JSON.parse(String(text || "")) } catch (e) { return null }
  if (!doc || typeof doc !== "object") return null
  var list = Array.isArray(doc.connections) ? doc.connections : []
  var out = []
  for (var i = 0; i < list.length && i < 64; i++) {
    var c = list[i]
    if (!c || typeof c.uuid !== "string" || c.uuid === "") continue
    var peers = Array.isArray(c.peers) ? c.peers : [0, 0]
    out.push({
      backend: c.backend === "netbird" ? "netbird" : "nm",
      peersConnected: Number(peers[0]) || 0,
      peersTotal: Number(peers[1]) || 0,
      name: String(c.name || c.uuid).slice(0, 128),
      uuid: c.uuid.slice(0, 64),
      kind: String(c.kind || "vpn").slice(0, 32),
      state: String(c.state || "deactivated").slice(0, 32),
      address: String(c.address || "").slice(0, 64),
      lastUsed: Number(c.lastUsed) || 0
    })
  }
  return { available: doc.available !== false, connections: out, error: String(doc.error || "") }
}

function isUp(c) { return !!c && c.state === "activated" }
function isBusy(c) { return !!c && (c.state === "activating" || c.state === "deactivating") }

function active(list) {
  return (list || []).filter(isUp)
}

// The connection a quick toggle should bring up: the most recently used one.
function quickTarget(list) {
  var best = null
  for (var i = 0; i < (list || []).length; i++) {
    if (!best || list[i].lastUsed > best.lastUsed) best = list[i]
  }
  return best
}

function stateKey(c) {
  var s = c ? c.state : ""
  if (s === "activated" || s === "activating" || s === "deactivating" || s === "needsLogin") return "state." + s
  return "state.deactivated"
}

// The argv that switches a connection on or off, per backend. Never a shell
// string: names go to the process as plain arguments.
function command(c, up) {
  if (c.backend === "netbird") {
    // `netbird up` opens the browser for SSO itself when a login is due.
    return up ? ["netbird", "up", "--profile", c.name] : ["netbird", "down"]
  }
  return ["nmcli", "connection", up ? "up" : "down", "uuid", c.uuid]
}

function hasBackend(list, backend) {
  return (list || []).some(function(c) { return c.backend === backend })
}

// First line of nmcli's error, without its "Error: " prefix.
function errorText(stderr) {
  var line = String(stderr || "").trim().split("\n")[0] || ""
  return line.replace(/^Error:\s*/, "").slice(0, 200)
}

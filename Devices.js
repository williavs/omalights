.pragma library

// Pure registry logic: parse devices.json, resolve a device's colour, build the argv that
// drives it. No QML and no I/O, so it is the same code for the panel and the service.
// The config format is documented in README.md — do not restate it here, it drifts.

/// {color}/{r}/{g}/{b} are the colour this light was assigned. Every other key in the
/// theme is also available by name — {background}, {foreground}, {accent}, {red} … — so a
/// device that wants more than one value (a board drawing a whole scene, a wallpaper
/// setter) can take whatever it needs instead of being squeezed through one colour.
function fill(text, hex, pal) {
  var h = String(hex).replace("#", "")
  var r = parseInt(h.substring(0, 2), 16) || 0
  var g = parseInt(h.substring(2, 4), 16) || 0
  var b = parseInt(h.substring(4, 6), 16) || 0
  var out = String(text)
    .replace(/\{color\}/g, h)
    .replace(/\{r\}/g, r)
    .replace(/\{g\}/g, g)
    .replace(/\{b\}/g, b)
  if (pal)
    for (var k in pal)
      out = out.replace(new RegExp("\\{" + k + "\\}", "g"), pal[k])
  return out
}

function namedTokens(d) {
  var probe = (d.url || "") + (d.body || "")
            + (Array.isArray(d.exec) ? d.exec.join(" ") : "")
  var out = []
  var seen = {}
  var re = /\{([A-Za-z_][A-Za-z0-9_]*)\}/g
  var m
  while ((m = re.exec(probe)) !== null) {
    var n = m[1]
    if (n === "color" || n === "r" || n === "g" || n === "b") continue
    if (!seen[n]) { seen[n] = true; out.push(n) }
  }
  return out
}

// ---- limits ----
//
// The registry is hand-edited, pasted into from forums, and written by coding agents, and
// every string in it ends up in a process argument. Bounds are enforced BEFORE anything is
// parsed, queued or handed to a shell, so a malformed or hostile file costs a visible error
// rather than an unbounded allocation or an argument list the kernel rejects.
//
// 256 KiB is far below the smallest ARG_MAX we target (2 MiB) and still absurdly generous:
// a 64-device registry is a few KB.
var LIMITS = {
  bytes: 262144,
  devices: 64,
  name: 128,
  url: 2048,
  body: 8192,
  method: 16,
  color: 64,
  serves: 64,
  execArgs: 32,
  execArg: 1024
}

/// Absent is fine; present-and-oversized is not.
function within(v, max) {
  return v === undefined || v === null || String(v).length <= max
}

function execWithin(exec) {
  if (!Array.isArray(exec)) return true
  if (exec.length > LIMITS.execArgs) return false
  for (var i = 0; i < exec.length; i++)
    if (!within(exec[i], LIMITS.execArg)) return false
  return true
}

// Defensive: a hand-edited registry must never break the bar. A malformed or oversized entry
// is dropped rather than thrown — silently, so a bad edit costs you one device, not the widget.
function parse(text) {
  var out = []
  var doc
  try {
    doc = JSON.parse(String(text))
  } catch (e) {
    return out
  }
  var list = Array.isArray(doc) ? doc : (doc && doc.devices)
  if (!Array.isArray(list)) return out
  for (var i = 0; i < list.length && out.length < LIMITS.devices; i++) {
    var d = list[i]
    if (!d || typeof d !== "object") continue
    if (!d.url && !(d.exec && d.exec.length)) continue
    // Bounds first: every one of these strings becomes a process argument.
    if (!within(d.name, LIMITS.name)) continue
    if (!within(d.url, LIMITS.url)) continue
    if (!within(d.body, LIMITS.body)) continue
    if (!within(d.method, LIMITS.method)) continue
    if (!within(d.color, LIMITS.color)) continue
    if (!within(d.serves, LIMITS.serves)) continue
    if (!execWithin(d.exec)) continue
    // A URL is http(s) or it is not a device. curl also speaks file://, scp:// and more, and
    // a pasted entry must not be able to turn a colour send into a read of the local disk.
    if (d.url && !/^https?:\/\//i.test(d.url)) continue
    if (d.method && !/^[A-Za-z]+$/.test(d.method)) continue
    out.push({
      name: String(d.name || d.url || "light"),
      url: d.url ? String(d.url) : "",
      body: d.body ? String(d.body) : "",
      method: d.method ? String(d.method) : "",
      exec: Array.isArray(d.exec) ? d.exec.map(String) : null,
      // Paused unless the entry says otherwise. A pasted recipe is executable, and nothing
      // in it runs until the user has read it and pressed resume — which writes follow:true.
      follow: d.follow === true,
      color: d.color ? String(d.color) : "border",
      // Some targets take a colour; others (an e-ink repaint, a wallpaper setter) read the
      // whole palette themselves and ignore what we pass. Inferred from whether the entry
      // actually uses a placeholder, so it needs no extra field to get right.
      takesColor: /\{(color|r|g|b)\}/.test(
        (d.url || "") + (d.body || "") + (Array.isArray(d.exec) ? d.exec.join(" ") : "")),
      // Which named theme values this target pulls, so a device wired to {background} says
      // "background" rather than a vague "whole theme".
      tokens: namedTokens(d),
      // Hostname for a URL target, so reachability can be probed without touching the
      // device's endpoint (which would change the colour it is showing).
      host: d.url ? ((String(d.url).match(/^https?:\/\/([^\/:]+)/) || [])[1] || "") : "",
      // Scheme, host AND PORT. A probe has to hit the port the device actually serves:
      // Home Assistant on :8123 answers nothing on 80, so probing the bare host marked
      // this plugin's own bundled example as offline.
      origin: d.url ? ((String(d.url).match(/^(https?:\/\/[^\/]+)/) || [])[1] || "") : "",
      // What this device RENDERS, in the user's words — "wallpaper", "icons", "bar logo".
      // Inference can only see which values a command reads, never what it draws with them,
      // so this is the one thing worth stating by hand.
      serves: d.serves ? String(d.serves) : "",
      // Shown under the name so a row says where the colour actually goes: the host for
      // a URL, the bare command name for exec (a full path just elides to noise).
      target: d.url ? String(d.url).replace(/^https?:\/\//, "").split("/")[0]
                    : (Array.isArray(d.exec) ? String(d.exec[0]).split("/").pop() : "")
    })
  }
  return out
}

// ---- per-theme arrangements ----
//
// A colour NAME already survives a theme switch, but one arrangement is shared by every
// theme: retune a lamp because orange looks wrong in rose-pine and you have silently
// overwritten what you chose for gruvbox. Each theme therefore remembers its own
// device->colour map, written automatically, with the device's `color` field as the
// fallback for a theme that has never been arranged.

function themeMap(rawDoc, themeName, create) {
  if (!rawDoc || !themeName) return null
  if (!rawDoc.themes) {
    if (!create) return null
    rawDoc.themes = {}
  }
  if (!rawDoc.themes[themeName]) {
    if (!create) return null
    rawDoc.themes[themeName] = {}
  }
  return rawDoc.themes[themeName]
}

function applyThemeColors(devices, rawDoc, themeName) {
  var m = themeMap(rawDoc, themeName, false)
  if (!m) return devices
  for (var i = 0; i < devices.length; i++)
    if (m[devices[i].name]) devices[i].color = m[devices[i].name]
  return devices
}

// ---- theme palette ----

/// Built from `omarchy-theme-color --all`, the shell's OWN resolver, rather than parsing
/// colors.toml here. That matters on a stock install: it resolves legacy ANSI-only themes
/// (color0..color15), aliases bg/fg to background/foreground, and derives colours a theme
/// never defined — brown, muted, selection, every bright_*. Hand-parsing the file gave 28
/// keys on this theme where the resolver gives 58.
///
/// `border` is not a colors.toml key — it is the Hyprland window border — so it is passed
/// in separately and simply absent on themes that do not set one.
function palette(tsvText, borderHex) {
  var map = {}
  var lines = String(tsvText).split("\n")
  for (var i = 0; i < lines.length; i++) {
    var p = lines[i].split("\t")
    if (p.length < 2) continue
    var v = p[1].trim().replace(/^#/, "")
    // Skips non-colour keys (mode, theme_type) and gradients without special-casing them.
    if (/^[0-9a-fA-F]{6}$/.test(v)) map[p[0].trim()] = v.toLowerCase()
  }
  var b = String(borderHex).trim().replace(/^#/, "")
  if (/^[0-9a-fA-F]{6}$/.test(b)) map["border"] = b.toLowerCase()
  return map
}

/// Falls back to the border colour so an unknown or misspelled name still lights up
/// rather than silently doing nothing.
function colorFor(dev, pal) {
  return pal[dev.color] || pal["border"] || pal["accent"] || "888888"
}

function paletteNames(pal) {
  var names = []
  for (var k in pal) names.push(k)
  return names.sort()
}

// ---- hosts ----
//
// Resolving a .local name costs ~5s EVERY call (measured: 5.02s by name, 0.11s by IP —
// there is no OS-level cache). With several lights that delay is the difference between
// the room changing instantly and changing half a minute later, so hostnames are
// resolved once and the IP is substituted into the URL.

/// Every host worth pinging, literal IPs INCLUDED. Distinct from hostsOf(), which answers
/// "what needs a DNS lookup" and so skips IPs — an IP needs no resolving but absolutely
/// needs a reachability check.
function probeHostsOf(devices) {
  var seen = {}
  var out = []
  for (var i = 0; i < devices.length; i++) {
    var h = devices[i].host
    if (!h || seen[h]) continue
    seen[h] = true
    out.push(h)
  }
  return out
}

/// One probe target per distinct host: the URL to actually request (scheme, resolved IP,
/// original port) paired with the host key the result is recorded under.
function probeTargetsOf(devices, hostMap) {
  var seen = {}
  var out = []
  for (var i = 0; i < devices.length; i++) {
    var d = devices[i]
    if (!d.host || !d.origin || seen[d.host]) continue
    seen[d.host] = true
    out.push({ host: d.host, url: applyHosts(d.origin, hostMap || {}) + "/" })
  }
  return out
}

function hostsOf(devices) {
  var seen = {}
  var out = []
  for (var i = 0; i < devices.length; i++) {
    var u = devices[i].url
    if (!u) continue
    var m = String(u).match(/^https?:\/\/([^\/:]+)/)
    if (!m) continue
    var h = m[1]
    // A literal IP needs no lookup.
    if (/^[0-9.]+$/.test(h) || seen[h]) continue
    seen[h] = true
    out.push(h)
  }
  return out
}

/// Parses "ip name" lines (one IPv4 per host, from `getent ahostsv4`) into {name: ip}.
function parseHosts(text) {
  var map = {}
  var lines = String(text).split("\n")
  for (var i = 0; i < lines.length; i++) {
    var parts = lines[i].trim().split(/\s+/)
    if (parts.length >= 2 && /^[0-9.]+$/.test(parts[0]))
      for (var j = 1; j < parts.length; j++) map[parts[j]] = parts[0]
  }
  return map
}

function applyHosts(url, hostMap) {
  var m = String(url).match(/^(https?:\/\/)([^\/:]+)(.*)$/)
  if (!m) return url
  var ip = hostMap[m[2]]
  return ip ? m[1] + ip + m[3] : url
}

// -f so an HTTP error status becomes a non-zero exit instead of a silent success.
//
// Every string here came from the registry, so each sits where curl can only read it as
// data: --data-raw rather than -d (to -d, a body beginning with @ names a local file to
// upload), and the URL after --, so a filled-in URL beginning with - is not an option. The
// scheme was checked at parse time. The outer timeout is added by the lane that runs this.
function argv(dev, hex, hostMap, pal) {
  if (dev.exec) return dev.exec.map(function (a) { return fill(a, hex, pal) })
  if (!dev.url) return null
  var cmd = ["curl", "-fsS", "-m", "4"]
  var method = dev.method || (dev.body ? "POST" : "GET")
  if (method !== "GET") cmd.push("-X", method)
  if (dev.body) cmd.push("--data-raw", fill(dev.body, hex, pal))
  cmd.push("--", fill(applyHosts(dev.url, hostMap || {}), hex, pal))
  return cmd
}

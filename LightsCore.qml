pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import "Devices.js" as Devices

// The data and transport layer, shared by the service (Main.qml) and the panel (Panel.qml).
//
// Both need exactly the same four things: read the registry and the theme palette, resolve
// hostnames once, push colours to devices, and write the registry back. That pipeline used
// to be implemented in both files and had already drifted — the service serialised its
// sends to protect a single-threaded microcontroller while the panel fired them all at
// once. One implementation, one behaviour.
Item {
  id: core

  readonly property string home: Quickshell.env("HOME")
  readonly property string appId: "io.github.williavs.theme-lights"
  readonly property string registryPath: home + "/.config/" + appId + "/devices.json"
  readonly property string themeDir: home + "/.local/state/omarchy/current/theme"

  property var rawDoc: ({})
  /// The file on disk exceeds Devices.LIMITS.bytes, so it was neither parsed nor written.
  property bool registryTooLarge: false
  property var devices: []
  property var palette: ({})
  property var hostIp: ({})
  property string themeName: ""

  readonly property string borderHex: palette["border"] || palette["accent"] || "888888"

  signal loaded()
  signal sendFinished(string name, bool ok)
  signal writeFailed()

  // ---- read ----

  /// An EMPTY registry that documents itself.
  ///
  /// It deliberately ships no example devices. Examples are entries that run — an `exec`
  /// executes on the user's machine on every theme change — and installing anything that
  /// runs, on a stranger's machine, before they have asked for it is the wrong default.
  /// Paused examples are only one click from running, and they read as a list of the
  /// hardware this plugin supports, which is the opposite of the point.
  ///
  /// The instructions live under "//": JSON has no comments, but a key nobody reads is
  /// indistinguishable from one, costs no parser, and survives every rewrite of the file
  /// because it stays in rawDoc.
  function starterRegistry() {
    return {
      "//": [
        "Omalights — every device listed here follows your Omarchy theme.",
        "",
        "A device is a name plus somewhere to send the colour:",
        "  name    shown in the panel",
        "  url     where to send it. no body = GET, with a body = POST",
        "  body    request body",
        "  method  override the HTTP method if you need to",
        "  exec    argv array to run instead of an HTTP call",
        "  color   which theme colour it follows (default: border)",
        "  serves  what it renders, in your words, e.g. wallpaper",
        "  follow  true to drive it. A new entry stays paused until you set this",
        "          or press resume in the panel",
        "",
        "Placeholders, substituted into url, body and every exec argument:",
        "  {color} = rrggbb        {r} {g} {b} = 0-255",
        "  any theme colour by name: {background} {foreground} {accent} {red} ...",
        "",
        "Anything reachable by an HTTP request or a shell command works —",
        "Home Assistant, WLED, Hue, an ESP32 bridge, a keyboard, an e-ink panel.",
        "",
        "An exec entry runs a command on your machine on every theme change, so",
        "read anything you paste from elsewhere before you set follow to true.",
        "",
        "The panel's \"Set up with my agent\" button hands this whole format to",
        "your coding agent, which can work out your hardware's endpoint and test",
        "it against the real device before writing the entry.",
        "",
        "Full documentation: https://github.com/williavs/omalights"
      ],
      devices: []
    }
  }

  function load() { loadProc.running = true }

  /// Re-derive the device list from the document already in memory. The panel edits rawDoc
  /// and calls this rather than assigning core.devices itself.
  function refreshFromDoc() { core.devices = core.reparse(JSON.stringify(core.rawDoc)) }

  /// Parse the registry and lay this theme's remembered arrangement over it.
  function reparse(text) {
    return Devices.applyThemeColors(Devices.parse(text), core.rawDoc, core.themeName)
  }

  /// Record a device's colour for the CURRENT theme, so switching away and back restores
  /// it instead of carrying one arrangement across every theme.
  function rememberColor(deviceName, colorName) {
    var m = Devices.themeMap(core.rawDoc, core.themeName, true)
    if (m) m[deviceName] = colorName
  }

  Process {
    id: loadProc
    // Everything the panel needs in one read. Uses omarchy's OWN palette resolver instead
    // of parsing colors.toml, and derives the window-border colour inline from the theme's
    // hyprland.lua — so the plugin depends on nothing outside a stock Omarchy install.
    // head -c, not cat: one byte past the limit is enough to KNOW the file is too big
    // without reading it. An unbounded read here would be an unbounded allocation driven by
    // a file anyone can write.
    // Paths are ARGUMENTS ($1..$4), not spliced into the script. They derive from $HOME
    // rather than from the registry, so this is consistency with the rule rather than a
    // live hole — but one shape, everywhere, is what makes the rule auditable.
    // Every producer is capped in bytes before its output reaches the long-lived shell, and
    // the whole read has a deadline: the resolver takes ~20ms, so 10s only ever fires on a
    // wedged producer, and a wedged producer must not wedge the bar.
    command: ["timeout", "-k", "5", "10", "sh", "-c",
      // Only a regular file is read. A planted FIFO would block this read forever and the
      // plugin would simply never load; a planted symlink would read something else as config.
      "{ [ ! -e \"$2\" ] || { [ ! -L \"$2\" ] && [ -f \"$2\" ]; }; } && head -c $1 -- \"$2\" 2>/dev/null; echo '@@P'; "
      + "omarchy-theme-color --all 2>/dev/null | head -c 65536; echo '@@T'; "
      + "grep -m1 active_border_color -- \"$3/hyprland.lua\" 2>/dev/null"
      + " | grep -m1 -oE '#[0-9a-fA-F]{6}' | head -c 64; echo '@@N'; "
      + "head -c 256 -- \"$4\" 2>/dev/null",
      "_", String(Devices.LIMITS.bytes + 1), core.registryPath, core.themeDir,
      core.home + "/.local/state/omarchy/current/theme.name"]
    stdout: StdioCollector {
      onStreamFinished: {
        var a = String(text).split("@@P")
        var b = (a[1] || "").split("@@T")
        var c = (b[1] || "").split("@@N")
        // First run: there is no registry at all. Writing a starter beats an empty panel
        // and a file path, because nobody should have to author this JSON from a blank
        // file. Every entry is paused, so nothing fires until the user enables one.
        var raw = String(a[0] || "")
        // Over the limit: refuse the whole document rather than parse a truncated prefix,
        // and latch it so nothing writes back over a file we never fully read.
        core.registryTooLarge = raw.length > Devices.LIMITS.bytes
        if (core.registryTooLarge) {
          core.rawDoc = ({ devices: [] })
        } else if (raw.trim() === "") {
          core.rawDoc = core.starterRegistry()
          core.persist()
        } else {
          try { core.rawDoc = JSON.parse(raw) } catch (e) { core.rawDoc = ({ devices: [] }) }
        }
        core.palette = Devices.palette(b[0] || "", c[0] || "")
        // Theme name first: the arrangement this theme remembers is layered on next.
        core.themeName = (c[1] || "").trim()
        // Parse from rawDoc, NOT from the file text: on first run that text is empty and the
        // starter we just wrote would land on disk but not in the panel, so a new user's
        // very first look is an empty list.
        core.devices = core.reparse(JSON.stringify(core.rawDoc))
        core.resolveHosts()
        core.loaded()
      }
    }
  }

  /// A .local lookup costs ~5s on EVERY call (measured: 5.02s by name, 0.11s by IP; there
  /// is no OS-level cache), so each host is resolved once and the IP is substituted in.
  property var pendingHosts: []

  function resolveHosts() {
    var want = Devices.hostsOf(core.devices).filter(function (h) { return !core.hostIp[h] })
    core.pendingHosts = want
    if (want.length === 0) { core.probeHosts(); return }
    // Bounded like every other producer: a deadline on the whole batch and a byte cap on
    // what comes back (64 hosts is a few KB).
    hostProc.command = ["timeout", "-k", "5", "15", "sh", "-c",
      '{ for h in "$@"; do getent ahostsv4 "$h" | { read ip _; [ -n "$ip" ] && echo "$ip $h"; } & done; wait; } | head -c 16384', "_"]
      .concat(want)
    hostProc.running = true
  }

  Process {
    id: hostProc
    stdout: StdioCollector {
      onStreamFinished: {
        var found = Devices.parseHosts(text)
        var merged = ({})
        for (var k in core.hostIp) merged[k] = core.hostIp[k]
        for (var j in found) merged[j] = found[j]
        core.hostIp = merged

        // A name that did not resolve is already proven unreachable — measured, a failing
        // .local lookup costs 10s. Waiting for the probe to say so too would leave a dead
        // device showing as healthy for that whole window on every panel open.
        var down = ({})
        for (var d in core.hostUp) down[d] = core.hostUp[d]
        for (var w = 0; w < core.pendingHosts.length; w++)
          if (!merged[core.pendingHosts[w]]) down[core.pendingHosts[w]] = false
        core.hostUp = down

        core.probeHosts()
      }
    }
  }

  // ---- reachability ----
  //
  // host -> true/false. Probed against the HOST ROOT, never the device's own endpoint:
  // hitting that would change the colour the light is showing. Any HTTP answer at all,
  // including a 404, proves the box is alive, so this deliberately drops curl's -f.
  property var hostUp: ({})

  // Every panel click does a load, and a load used to probe — so clicking around fired a
  // request at every device, racing the colour send that same click asked for. Reachability
  // does not change on a click. The cost of the window is that a device which comes back up
  // keeps being skipped until it expires.
  property double lastProbe: 0

  function probeHosts() {
    if (Date.now() - core.lastProbe < 15000) return
    var targets = Devices.probeTargetsOf(core.devices, core.hostIp)
    if (targets.length === 0) return
    core.lastProbe = Date.now()
    var args = targets.map(function (t) { return t.url + "|" + t.host })
    probeProc.command = ["timeout", "-k", "5", "15", "sh", "-c",
      '{ for a in "$@"; do url=${a%%|*}; name=${a#*|}; '
      + 'if curl -s -m 2 -o /dev/null -- "$url"; then echo "$name up"; '
      + 'else echo "$name down"; fi & done; wait; } | head -c 16384', "_"].concat(args)
    probeProc.running = true
  }

  Process {
    id: probeProc
    stdout: StdioCollector {
      onStreamFinished: {
        var up = ({})
        var lines = String(text).split("\n")
        for (var i = 0; i < lines.length; i++) {
          var p = lines[i].trim().split(/\s+/)
          if (p.length === 2) up[p[0]] = (p[1] === "up")
        }
        core.hostUp = up
      }
    }
  }

  // ---- write ----

  /// Private, atomic, and anchored. This file can hold device credentials — a Home Assistant
  /// token in a URL or body is the normal case — and a plugin runs as the user, so anything
  /// else running as the user could race the write: swap the directory for a symlink between
  /// a check and its use, pre-plant a FIFO at a predictable temp name, redirect the rename.
  /// A shell cannot hold a directory open, so the write is done by registry-write.py: it
  /// opens the directory ONCE (O_NOFOLLOW, ownership checked and 0700 applied through that
  /// descriptor), creates a random O_EXCL 0600 temp file relative to it, and renames
  /// relative to it. The document goes in on stdin, so the helper bounds it in bytes rather
  /// than the kernel bounding it per argument. A symlink at the destination is refused rather
  /// than silently replaced — the stow case.
  readonly property string writer:
    Qt.resolvedUrl("registry-write.py").toString().replace(/^file:\/\//, "")
  property string pendingDoc: ""

  function persist() {
    var doc = JSON.stringify(core.rawDoc, null, 2)
    // Never write back a document we refused to read: that would truncate the user's file.
    if (core.registryTooLarge || doc.length > Devices.LIMITS.bytes) {
      core.writeFailed()
      return
    }
    // One write at a time. A persist that lands while the previous one is still running is
    // held and written after it, so a quick pair of clicks cannot lose the later state.
    if (writeProc.running) { core.pendingDoc = doc; return }
    core.write(doc)
  }
  function write(doc) {
    writeProc.command = ["python3", core.writer, core.registryPath, String(Devices.LIMITS.bytes)]
    writeProc.stdinEnabled = true
    writeProc.running = true
    writeProc.write(doc)
    writeProc.stdinEnabled = false
  }
  // A failed write must be visible: otherwise the panel shows a colour that never reached
  // the file, and you find out on the next restart.
  Process {
    id: writeProc
    onExited: function (code) {
      if (code !== 0) core.writeFailed()
      if (core.pendingDoc) { var d = core.pendingDoc; core.pendingDoc = ""; core.write(d) }
    }
  }

  // ---- send ----
  //
  // There is exactly one reason to serialise sends: several lights can sit behind a single
  // microcontroller, and concurrent requests starve its HTTP server — the failure that made
  // the lamp bridge look broken. That is a fact about a DESTINATION, so it is enforced per
  // destination: one lane per host, plus one per exec device, since a command's real target
  // cannot be known from here.
  //
  // Lanes run independently, which is all the hardware ever required. A lamp waits for the
  // lamp beside it on the same bridge and for nothing else. Measured, a keyboard animation
  // is 5.3s and an e-ink repaint 4.8s; under one shared queue those sat in front of a lamp
  // flash the user had just clicked for.

  Component { id: laneComp; SendLane {} }
  property var lanes: ({})

  function keyOf(dev) { return dev.host || ("exec:" + dev.name) }

  function laneFor(key) {
    if (!core.lanes[key]) {
      var l = laneComp.createObject(core)
      l.finished.connect(core.sendFinished)
      core.lanes[key] = l
    }
    return core.lanes[key]
  }

  /// items: [{ dev, hex }] -> { laneKey: [{ name, cmd }] }. Resolving argv here keeps every
  /// decision needing the palette, the host cache or reachability in one place, and leaves
  /// the lane a dumb runner.
  function group(items) {
    var m = ({})
    for (var i = 0; i < items.length; i++) {
      var dev = items[i].dev
      // A device whose host did not answer is skipped rather than waited on.
      if (dev.host && core.hostUp[dev.host] === false) {
        core.sendFinished(dev.name, false)
        continue
      }
      var cmd = Devices.argv(dev, items[i].hex, core.hostIp, core.palette)
      if (!cmd) continue
      var k = core.keyOf(dev)
      if (!m[k]) m[k] = []
      m[k].push({ name: dev.name, cmd: cmd })
    }
    return m
  }

  /// Background work — a theme broadcast, Unify, Spread. `replace` drops anything still
  /// pending, including on lanes this batch never mentions: otherwise a light dropped from
  /// the registry keeps its stale send.
  function enqueue(items, replace) {
    var byLane = core.group(items)
    if (replace === true)
      for (var stale in core.lanes)
        if (!byLane[stale]) core.lanes[stale].enqueue([], true)
    for (var k in byLane) core.laneFor(k).enqueue(byLane[k], replace === true)
  }

  /// A send someone is watching happen. It goes to the front of its OWN lane, so traffic to
  /// a different device never holds it up.
  function enqueueNow(items) {
    var byLane = core.group(items)
    for (var k in byLane) core.laneFor(k).enqueueNow(byLane[k])
  }

  function enqueueFollowers(replace) {
    var items = []
    for (var i = 0; i < core.devices.length; i++)
      if (core.devices[i].follow)
        items.push({ dev: core.devices[i], hex: Devices.colorFor(core.devices[i], core.palette) })
    core.enqueue(items, replace === true)
  }

}

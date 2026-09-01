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
  property var devices: []
  property var palette: ({})
  property var hostIp: ({})
  property string themeName: ""

  readonly property string borderHex: palette["border"] || palette["accent"] || "888888"

  signal loaded()
  signal sendFinished(string name, bool ok)
  signal drained()
  signal writeFailed()

  // ---- read ----

  /// One example per way of reaching a light, all paused. The user deletes the rows that do
  /// not match their hardware and unpauses the one that does — which is a far shorter path
  /// than writing this file from scratch.
  function starterRegistry() {
    return {
      devices: [
        { name: "Home Assistant", follow: false, serves: "example",
          url: "http://homeassistant.local:8123/api/services/light/turn_on",
          method: "POST",
          body: "{\"entity_id\":\"light.living_room\",\"rgb_color\":[{r},{g},{b}]}" },
        { name: "WLED strip", follow: false, serves: "example",
          url: "http://wled.local/json/state",
          body: "{\"seg\":[{\"col\":[[{r},{g},{b}]]}]}" },
        // omarchy's own sender, NOT notify-send: libnotify is only pulled in as a
        // dependency of optional packages, so notify-send can be absent on a minimal
        // install — and this is the example people are told to try first.
        { name: "Shell command", follow: false, serves: "example",
          exec: ["omarchy", "notification", "send", "Omalights", "theme colour is {color}"] }
      ]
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
    command: ["sh", "-c",
      "cat " + core.registryPath + " 2>/dev/null; echo '@@P'; "
      + "omarchy-theme-color --all 2>/dev/null; echo '@@T'; "
      + "grep -m1 active_border_color " + core.themeDir + "/hyprland.lua 2>/dev/null"
      + " | grep -m1 -oE '#[0-9a-fA-F]{6}'; echo '@@N'; "
      + "cat " + core.home + "/.local/state/omarchy/current/theme.name 2>/dev/null"]
    stdout: StdioCollector {
      onStreamFinished: {
        var a = String(text).split("@@P")
        var b = (a[1] || "").split("@@T")
        var c = (b[1] || "").split("@@N")
        // First run: there is no registry at all. Writing a starter beats an empty panel
        // and a file path, because nobody should have to author this JSON from a blank
        // file. Every entry is paused, so nothing fires until the user enables one.
        if (String(a[0] || "").trim() === "") {
          core.rawDoc = core.starterRegistry()
          core.persist()
        } else {
          try { core.rawDoc = JSON.parse(a[0]) } catch (e) { core.rawDoc = ({ devices: [] }) }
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
    hostProc.command = ["sh", "-c", 'for h in "$@"; do getent hosts "$h" & done; wait', "_"]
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

  function probeHosts() {
    var targets = Devices.probeTargetsOf(core.devices, core.hostIp)
    if (targets.length === 0) return
    var args = targets.map(function (t) { return t.url + "|" + t.host })
    probeProc.command = ["sh", "-c",
      'for a in "$@"; do url=${a%%|*}; name=${a#*|}; '
      + 'if curl -s -m 2 -o /dev/null "$url"; then echo "$name up"; '
      + 'else echo "$name down"; fi & done; wait', "_"].concat(args)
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

  /// Atomic: a half-written registry would break the panel on its next open.
  function persist() {
    writeProc.command = ["sh", "-c",
      'mkdir -p "$(dirname "$2")" && printf %s "$1" > "$2".tmp && mv "$2".tmp "$2"',
      "_", JSON.stringify(core.rawDoc, null, 2), core.registryPath]
    writeProc.running = true
  }
  // A failed write must be visible: otherwise the panel shows a colour that never reached
  // the file, and you find out on the next restart.
  Process {
    id: writeProc
    onExited: function (code) { if (code !== 0) core.writeFailed() }
  }

  // ---- send ----
  //
  // Strictly one at a time. Several lights can sit behind a single microcontroller, and
  // firing concurrent requests at one of those starves its HTTP server — the failure that
  // made the lamp bridge look broken. Sequential also means a theme switch mid-broadcast
  // cannot interleave two colours.

  property var queue: []
  property bool sending: false

  /// items: [{ dev, hex }]. `replace` drops anything still pending, which is what a new
  /// theme wants; the panel appends instead so a flash is not swallowed.
  function enqueue(items, replace) {
    core.queue = replace ? items : core.queue.concat(items)
    if (!core.sending) { core.sending = true; core.step() }
  }

  function enqueueFollowers(replace) {
    var items = []
    for (var i = 0; i < core.devices.length; i++)
      if (core.devices[i].follow)
        items.push({ dev: core.devices[i], hex: Devices.colorFor(core.devices[i], core.palette) })
    core.enqueue(items, replace === true)
  }

  function step() {
    if (core.queue.length === 0) {
      core.sending = false
      core.drained()
      return
    }
    var item = core.queue[0]
    core.queue = core.queue.slice(1)
    // A device whose host just failed to answer gets skipped rather than waited on. On a
    // desk where every device is independent, waiting out each dead one's full timeout
    // delays the live ones for nothing.
    if (item.dev.host && core.hostUp[item.dev.host] === false) {
      core.sendFinished(item.dev.name, false)
      Qt.callLater(core.step)
      return
    }
    var cmd = Devices.argv(item.dev, item.hex, core.hostIp, core.palette)
    if (!cmd) { core.step(); return }
    core.sendingName = item.dev.name
    sendProc.command = cmd
    sendProc.running = true
    sendWatchdog.restart()
  }

  // onExited is the only thing that advances the queue, and a process that fails to START
  // never emits it — which would leave `sending` true and the queue silently dead for every
  // device, permanently. Longer than curl's -m 4 and exec's timeout 15, so it only fires
  // when something has genuinely gone wrong rather than merely slow.
  property bool abandoned: false
  Timer {
    id: sendWatchdog
    interval: 20000
    onTriggered: {
      if (sendProc.running) {
        core.abandoned = true
        sendProc.signal(9)          // its exit will advance the queue the normal way
      } else {
        core.sendFinished(core.sendingName, false)
        core.step()
      }
    }
  }

  // Sends are strictly sequential, so exactly one process object is ever in flight —
  // building and destroying one per device was allocation churn for no benefit.
  property string sendingName: ""
  Process {
    id: sendProc
    onExited: function (code) {
      sendWatchdog.stop()
      core.sendFinished(core.sendingName, code === 0 && !core.abandoned)
      core.abandoned = false
      Qt.callLater(core.step)
    }
  }
}

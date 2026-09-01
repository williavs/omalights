import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons

// Headless service: broadcast the theme's colours whenever the theme changes, and hand the
// keyboard to the lock animation while the session is locked.
//
//  - Color.accent changes at the `applyTheme` IPC (START of omarchy-theme-set)
//  - lock state: the lock plugin's service exposes `locked`; we bind to it via
//    shell.serviceFor() when reachable, else poll the documented `omarchy-shell lock
//    isLocked` IPC every 2s. Locked -> lock-lights runs until unlock (SIGTERM restores).
//
// Reading the registry, resolving hosts and pushing colours all live in LightsCore, which
// the panel shares.
Item {
  id: root
  property bool armed: false
  property string lastAccent: ""
  property bool locked: false
  readonly property string home: Quickshell.env("HOME")

  // The message goes in as an ARGUMENT, never concatenated into the script. Device names
  // come from devices.json, and inside a double-quoted shell string $(...) still runs — so
  // a device named `foo$(...)` executed its own name the moment that device failed to send.
  // umask for the same reason persist() sets a mode: this is the plugin's other file, and a
  // world-readable log of which devices exist and when they failed is not something to
  // create by accident. It carries no URLs or credentials by design — only names and status.
  function log(m) {
    Quickshell.execDetached(["sh", "-c",
      'umask 077; printf "%s %s\\n" "$(date +%T)" "$1" >> "$2"',
      "_", String(m), root.home + "/.cache/theme-lights-plugin.log"])
  }

  // A load is also how the host cache is warmed at startup, which must NOT drive the
  // lights: re-broadcasting on every shell restart would repaint the e-ink board each time.
  property bool pendingBroadcast: false

  LightsCore {
    id: core
    // Re-read on every broadcast, so a light added by hand (or by the user's coding agent)
    // takes effect on the next theme change with no reload.
    onLoaded: {
      if (!root.pendingBroadcast) return
      root.pendingBroadcast = false
      root.log("broadcast -> " + core.devices.length + " lights")
      core.enqueueFollowers(true)
    }
    onSendFinished: function (name, ok) { if (!ok) root.log("  " + name + " FAILED") }
  }

  Connections {
    target: Color
    function onAccentChanged() {
      var a = String(Color.accent)
      if (!root.armed) { root.armed = true; root.lastAccent = a; return }
      if (a === root.lastAccent) return
      root.lastAccent = a
      // A theme switch mid-broadcast replaces the pending queue rather than interleaving.
      root.pendingBroadcast = true
      core.load()
    }
  }

  // ---- lock ----
  //
  // A command the user configures, never a hardcoded path — a path in one person's
  // ~/.local/bin is a switch wired to a binary nobody else has. Absent `lockCommand`,
  // locking does nothing.
  readonly property var lockCommand:
    (core.rawDoc && Array.isArray(core.rawDoc.lockCommand)) ? core.rawDoc.lockCommand : []

  Process { id: lockCanvas }

  onLockedChanged: {
    log("locked=" + locked)
    if (root.lockCommand.length === 0) return
    if (locked) {
      if (!lockCanvas.running) { lockCanvas.command = root.lockCommand; lockCanvas.running = true }
    } else if (lockCanvas.running) {
      lockCanvas.signal(15)
    }
  }

  // NOTHING here runs unless a lockCommand is configured. Without one there is no lock
  // behaviour to drive, so resolving a lock service or polling for lock state would be pure
  // cost — and permanent cost on any machine where the service never resolves.
  readonly property bool lockWanted: root.lockCommand.length > 0

  // Resolved with retries rather than once at creation: a one-shot silently binds to null
  // whenever the lock plugin loads after this one, which is decided by plugin load order.
  property var lockSvc: null

  // The lock service has no fixed id. omarchy.lock is the stock one; anybody who cloned it
  // to customise their lock screen has an id only they know, so it is configurable rather
  // than guessed from a list this plugin cannot possibly keep up to date.
  readonly property var lockServiceIds:
    (core.rawDoc && core.rawDoc.lockService)
      ? [String(core.rawDoc.lockService)] : ["omarchy.lock"]

  Timer {
    interval: 500
    repeat: true
    running: root.lockWanted && root.lockSvc === null && tries < 20
    property int tries: 0
    onTriggered: {
      tries++
      if (typeof shell !== "undefined" && shell && shell.serviceFor)
        for (var i = 0; i < root.lockServiceIds.length && !root.lockSvc; i++)
          root.lockSvc = shell.serviceFor(root.lockServiceIds[i])
      if (root.lockSvc) root.log("lockSvc resolved after " + tries + " tries")
    }
  }
  Connections {
    target: root.lockSvc
    ignoreUnknownSignals: true
    function onLockedChanged() { root.locked = root.lockSvc.locked }
  }

  Process {
    id: lockPoll
    command: ["omarchy-shell", "lock", "isLocked"]
    stdout: StdioCollector { onStreamFinished: root.locked = (String(text).trim() === "true") }
  }
  // Fallback for when no lock service could be resolved — and gated on lockWanted, or it
  // would spawn a subprocess every 2s forever on every machine that has no lock command.
  Timer {
    interval: 2000
    running: root.lockWanted && root.lockSvc === null
    repeat: true
    onTriggered: if (!lockPoll.running) lockPoll.running = true
  }

  Component.onCompleted: {
    root.armed = true
    root.lastAccent = String(Color.accent)
    log("loaded lockSvc=" + (root.lockSvc ? "service" : "null->poll"))
    if (root.lockSvc) root.locked = root.lockSvc.locked
    // Warm the host cache at startup so the FIRST theme change is already fast.
    core.load()
  }
}

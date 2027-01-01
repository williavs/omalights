import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons
import "Devices.js" as Devices

// Headless service: broadcast the theme's colours whenever the theme changes, and hand the
// keyboard to the lock animation while the session is locked.
//
//  - Commons.Color.accent changes at the `applyTheme` IPC (START of omarchy-theme-set)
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

  // journald, not a file. A log written through `>>` to a fixed path was one more place a
  // pre-planted symlink could turn into a write to an arbitrary user-owned file, and the shell
  // already gives every plugin a log: `journalctl --user | grep theme-lights`.
  function log(m) { console.log("[theme-lights] " + String(m)) }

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
    target: Commons.Color
    function onAccentChanged() {
      var a = String(Commons.Color.accent)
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
  // locking does nothing. Bounded exactly like a device's exec (argument count and length)
  // before it can become argv.
  readonly property var lockCommand: {
    var c = core.rawDoc ? core.rawDoc.lockCommand : null
    return (Array.isArray(c) && c.length > 0 && Devices.execWithin(c)) ? c.map(String) : []
  }

  // The lock command has no deadline of its own on purpose: it runs for exactly as long as
  // the session is locked. The deadline is on teardown. setsid makes it a process-group
  // leader, so unlock TERMs the whole group — children included — and KILLs whatever
  // ignored that 5s later. The pgid is taken before the leader can exit, so a straggler
  // stays addressable after it.
  Process { id: lockCanvas }

  onLockedChanged: {
    log("locked=" + locked)
    if (root.lockCommand.length === 0) return
    if (locked) {
      if (!lockCanvas.running) {
        lockCanvas.command = ["setsid"].concat(root.lockCommand)
        lockCanvas.running = true
      }
    } else if (lockCanvas.running) {
      Quickshell.execDetached(["sh", "-c",
        'kill -TERM -- "-$1"; sleep 5; kill -KILL -- "-$1" 2>/dev/null',
        "_", String(lockCanvas.processId)])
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
    root.lastAccent = String(Commons.Color.accent)
    log("loaded lockSvc=" + (root.lockSvc ? "service" : "null->poll"))
    if (root.lockSvc) root.locked = root.lockSvc.locked
    // Warm the host cache at startup so the FIRST theme change is already fast.
    core.load()
  }
}

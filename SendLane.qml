pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Io

// One destination, one command at a time.
//
// There is exactly one reason sends are serialised: several lights can sit behind a single
// microcontroller, and concurrent requests starve its HTTP server. That is a fact about a
// DESTINATION, not about the plugin — so one lane is created per destination and they run
// independently. A lamp waits for the lamp beside it on the same bridge, and for nothing
// else.
//
// This lane knows nothing about colours, hosts or the registry: it is handed finished argv
// and reports which name succeeded. Deciding WHAT to run belongs to LightsCore.
Item {
  id: lane

  /// jobs: [{ name, cmd }]
  property var queue: []
  property bool sending: false
  property string sendingName: ""
  property bool abandoned: false

  signal finished(string name, bool ok)

  /// Background work — a theme broadcast, Unify, Spread. `replace` drops anything still
  /// pending on this lane, which is what a new theme wants.
  function enqueue(jobs, replace) {
    lane.queue = replace ? jobs : lane.queue.concat(jobs)
    lane.pump()
  }

  /// A send someone is watching happen, so it goes to the FRONT — ahead of background work,
  /// though never interrupting what is already running: killing a user's running command to
  /// look more responsive is the wrong trade.
  ///
  /// Pending jobs for the same device are DROPPED rather than reordered. A flash still
  /// queued when its own restore arrives would otherwise be sent after that restore and
  /// leave the light stuck white.
  function enqueueNow(jobs) {
    var superseded = ({})
    for (var i = 0; i < jobs.length; i++) superseded[jobs[i].name] = true
    lane.queue = jobs.concat(lane.queue.filter(function (j) { return !superseded[j.name] }))
    lane.pump()
  }

  function pump() { if (!lane.sending) { lane.sending = true; lane.step() } }

  function step() {
    if (lane.queue.length === 0) { lane.sending = false; return }
    var job = lane.queue[0]
    lane.queue = lane.queue.slice(1)
    lane.sendingName = job.name
    proc.command = job.cmd
    proc.running = true
    watchdog.restart()
  }

  // onExited is the only thing that advances a lane, and a process that fails to START
  // never emits it — which would leave this destination silently dead forever. Longer than
  // curl's -m 4 and exec's timeout 15, so it only fires when something has genuinely gone
  // wrong rather than merely slow.
  Timer {
    id: watchdog
    interval: 20000
    onTriggered: {
      if (proc.running) {
        lane.abandoned = true
        proc.signal(9)              // its exit advances the lane the normal way
      } else {
        lane.finished(lane.sendingName, false)
        lane.step()
      }
    }
  }

  Process {
    id: proc
    onExited: function (code) {
      watchdog.stop()
      lane.finished(lane.sendingName, code === 0 && !lane.abandoned)
      lane.abandoned = false
      Qt.callLater(lane.step)
    }
  }
}

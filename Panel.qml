pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Devices.js" as Devices

// Theme Lights — the panel. Presentation and user intent only; reading the registry,
// resolving hosts, pushing colours and writing the file all live in LightsCore, shared
// with the headless service.
//
// Adding a light is a config edit (a name and a URL, which the user's own coding agent can
// write). Choosing WHICH theme colour a light follows is a preference, so that one field is
// clickable here.
Panel {
  id: root
  moduleName: "io.github.williavs.theme-lights"
  ipcTarget: "io.github.williavs.theme-lights"
  manageIpc: false
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property bool vertical: bar ? bar.vertical : false
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  property var results: ({})
  property int openRow: -1
  /// Which row is being renamed in place, if any.
  property int renamingRow: -1
  /// Bumped after the wallpaper changes, purely to give the thumbnail a fresh URL.
  property int bgTick: 0
  /// Set if the registry could not be written — a change you made did not persist.
  property bool registryUnwritable: false

  /// Nothing is being driven yet, so the user is still setting up — whether that is because
  /// every device is paused or because there are none at all. It deliberately does NOT
  /// require devices to exist: someone who emptied the registry is the person most in need
  /// of the help, and gating on `haveDevices` hid it from exactly them.
  readonly property bool onboarding: followCount === 0

  // Handing the job to the user's own agent instead of shipping a scanner. A scanner can
  // only recognise hardware someone anticipated; an agent can read a device's docs, handle
  // hardware neither of us has heard of, and curl the endpoint to check before writing it.
  // `omarchy agent prompt` dispatches to whatever agent they have set, so nothing here is
  // tied to one vendor.
  //
  // The prompt carries the whole contract. A cold agent given "add a light" would guess the
  // schema; given this, it does not have to.
  readonly property string agentPrompt:
      "Help me add a device to the Omarchy theme-lights plugin, which broadcasts my "
    + "desktop theme's colours to lights and displays.\n\n"
    + "Registry file: " + core.registryPath + "\n\n"
    + "Each entry in \"devices\" is a name plus somewhere to send the colour:\n"
    + "  name    shown in the panel\n"
    + "  url     where to send it. No \"body\" means GET, with \"body\" means POST\n"
    + "  body    request body\n"
    + "  method  override the HTTP method if needed\n"
    + "  exec    argv array to run instead of an HTTP call\n"
    + "  color   which theme colour it follows (default \"border\")\n"
    + "  serves  what it renders, in plain words, e.g. \"wallpaper\"\n"
    + "  follow  true to drive it; an entry without it stays paused until resumed in the panel\n\n"
    + "Placeholders substituted into url, body and every exec argument:\n"
    + "  {color} = rrggbb, {r} {g} {b} = decimal 0-255 of this device's colour.\n"
    + "  Any theme colour by name too: {background} {foreground} {accent} {red} etc.\n"
    + "  An entry using NO placeholder is treated as following the whole theme and gets "
    + "no colour picker.\n\n"
    + "Please ask me what hardware I want to add, work out the correct endpoint for it "
    + "(Home Assistant, WLED, Hue, an ESP32 bridge, a shell command, anything reachable), "
    + "TEST it with curl so we know it really changes the light, then add the entry. Leave "
    + "\"follow\" out: a new entry starts paused and I will resume it from the panel after "
    + "reading it. Keep the existing entries and the \"themes\" block untouched."

  /// Launch it in the user's configured agent.
  function setupWithAgent() {
    Quickshell.execDetached(["omarchy", "agent", "prompt", root.agentPrompt])
  }
  /// Or hand them the same text, for pasting into a conversation they already have open —
  /// which is where most people already are.
  function copyAgentPrompt() {
    Quickshell.execDetached(["wl-copy", root.agentPrompt])
    root.promptCopied = true
    copiedTimer.restart()
  }
  property bool promptCopied: false
  Timer { id: copiedTimer; interval: 2000; onTriggered: root.promptCopied = false }

  function nextBackground() {
    bgProc.running = true
  }
  Process {
    id: bgProc
    command: ["omarchy", "theme", "bg", "next"]
    // The symlink is repointed by the command, so the thumbnail can only reload once it
    // has actually exited.
    onExited: root.bgTick++
  }

  readonly property var devices: core.devices
  readonly property string borderHex: core.borderHex
  readonly property bool haveDevices: devices.length > 0
  readonly property int followCount: devices.filter(function (d) { return d.follow }).length
  /// A device is in trouble if its last send failed OR its host did not answer the probe.
  /// Paused devices are excluded: nothing is being sent to them, so their reachability is
  /// not a problem to report — a fresh install of paused examples announced "1 unreachable"
  /// before the user had asked it to drive anything.
  readonly property int troubleCount: devices.filter(function (d) {
    return d.follow
        && (root.results[d.name] === "fail"
            || (d.host !== "" && core.hostUp[d.host] === false))
  }).length

  // The theme defines near-black backgrounds too; offering those as lamp colours would just
  // look like a broken light. This is the subset worth pointing a lamp at.
  readonly property var swatchOrder: [
    "border", "accent", "foreground", "red", "orange", "yellow",
    "green", "cyan", "blue", "magenta", "brown", "muted"
  ]
  readonly property var swatches:
    swatchOrder.filter(function (n) { return !!core.palette[n] })
  /// Which palette entries are actually on the walls, so the band can show the theme with
  /// the room's colours standing proud of the rest.
  readonly property var usedColors: {
    var m = ({})
    for (var i = 0; i < devices.length; i++)
      if (devices[i].follow && devices[i].takesColor) m[devices[i].color] = true
    return m
  }

  LightsCore {
    id: core
    onSendFinished: function (name, ok) { root.mark(name, ok ? "ok" : "fail") }
    onWriteFailed: root.registryUnwritable = true
    // Every write re-reads the file first, so an edit made while the panel is open — the
    // documented way to add hardware — is not clobbered by the next click.
    onLoaded: {
      if (root.pendingMutations.length === 0) return
      var fn = root.pendingMutations[0]
      root.pendingMutations = root.pendingMutations.slice(1)
      fn()
      // Each queued edit gets its own fresh read, so it applies to the file as it is now
      // rather than to whatever the previous edit assumed.
      if (root.pendingMutations.length > 0) core.load()
    }
  }

  function mark(name, state) {
    var next = ({})
    for (var k in results) next[k] = results[k]
    next[name] = state
    results = next
  }

  // ---- edits ----
  //
  // Devices are re-found by NAME after the reload: the file may have gained or lost entries
  // since the click, and an index would then point at the wrong light.
  // A QUEUE, not a single slot. Two edits arriving before the in-flight reload resolves —
  // trivial from a script hitting the IPC verbs back to back — would otherwise drop the
  // first one silently.
  property var pendingMutations: []
  function mutate(fn) {
    root.pendingMutations = root.pendingMutations.concat([fn])
    if (root.pendingMutations.length === 1) core.load()
  }
  function indexOfName(name) {
    for (var i = 0; i < core.devices.length; i++)
      if (core.devices[i].name === name) return i
    return -1
  }
  function commit() {
    core.persist()
    core.refreshFromDoc()
  }

  // Colours are recorded against the CURRENT theme, so each theme keeps its own
  // arrangement with no save step. `follow` stays global — pausing a light is about the
  // light, not about which theme happens to be active.
  function assign(index, colorName) {
    var name = core.devices[index] ? core.devices[index].name : ""
    root.mutate(function () {
      var i = root.indexOfName(name)
      if (i < 0) return
      core.rememberColor(name, colorName)
      root.commit()
      if (core.devices[i])
        core.enqueueNow([{ dev: core.devices[i], hex: Devices.colorFor(core.devices[i], core.palette) }])
    })
  }

  /// Stop or resume driving one light. `follow` is the only field in the registry with real
  /// behaviour and no control, and pausing a light mid-session (someone's asleep, a board is
  /// being debugged) is the thing you actually want from a row.
  function toggleFollow(index) {
    var name = core.devices[index] ? core.devices[index].name : ""
    root.mutate(function () {
      var i = root.indexOfName(name)
      var list = core.rawDoc && core.rawDoc.devices
      if (i < 0 || !Array.isArray(list) || !list[i]) return
      var on = !core.devices[i].follow
      list[i].follow = on
      root.commit()
      // Resuming should catch the light up immediately, not wait for a theme change.
      if (on && core.devices[i])
        core.enqueueNow([{ dev: core.devices[i], hex: Devices.colorFor(core.devices[i], core.palette) }])
    })
  }

  /// Rename a light. The per-theme colour maps are keyed by NAME, so every theme's entry
  /// has to move with it or that light silently loses its arrangement everywhere.
  function renameDevice(index, newName) {
    var oldName = core.devices[index] ? core.devices[index].name : ""
    var next = String(newName || "").trim()
    if (!next || next === oldName) return
    root.mutate(function () {
      var i = root.indexOfName(oldName)
      var list = core.rawDoc && core.rawDoc.devices
      if (i < 0 || !Array.isArray(list) || !list[i]) return
      list[i].name = next
      var themes = core.rawDoc.themes
      if (themes)
        for (var t in themes)
          if (themes[t][oldName] !== undefined) {
            themes[t][next] = themes[t][oldName]
            delete themes[t][oldName]
          }
      root.commit()
    })
  }

  /// Send the whole room to one colour of the theme.
  function unifyTo(colorName) {
    root.mutate(function () {
      for (var i = 0; i < core.devices.length; i++)
        if (core.devices[i].takesColor)
          core.rememberColor(core.devices[i].name, colorName)
      root.commit()
      core.enqueueFollowers(true)
    })
  }

  /// A fresh mix of the theme's colours across the lights.
  function spread() {
    root.mutate(function () {
      var list = core.rawDoc && core.rawDoc.devices
      if (!Array.isArray(list)) return
      // Distinct by resolved HEX, not by name. A theme can map accent, blue and border onto
      // one value (rose-pine does); those "different" names would spread nothing.
      var seen = ({})
      var pool = []
      for (var s = 0; s < root.swatches.length; s++) {
        var hex = core.palette[root.swatches[s]]
        if (hex && !seen[hex]) { seen[hex] = true; pool.push(root.swatches[s]) }
      }
      if (pool.length === 0) return
      for (var p = pool.length - 1; p > 0; p--) {   // shuffle: a different mix each press
        var q = Math.floor(Math.random() * (p + 1))
        var tmp = pool[p]; pool[p] = pool[q]; pool[q] = tmp
      }
      var k = 0
      for (var i = 0; i < core.devices.length; i++)
        if (core.devices[i].takesColor)
          core.rememberColor(core.devices[i].name, pool[k++ % pool.length])
      root.commit()
      core.enqueueFollowers(true)
    })
  }

  // ponytail: no undo. Spread is random, so what it overwrote was random too and another
  // press gives you another mix; Unify is one click on any band swatch. There is no state
  // here that costs more than one click to recreate.

  // ---- actions ----
  function resend() { root.mutate(function () { core.enqueueFollowers(true) }) }

  /// Pulse one light bright, then back to its own colour, so a human can tell which physical
  /// light a row refers to. A board that repaints itself from the whole palette has nothing
  /// to flash, and firing it anyway reported a healthy device as unreachable.
  function identify(dev) {
    if (!dev.takesColor) return
    // One light can be mid-flash at a time. Pressing a second bulb inside the flash window
    // used to overwrite the first light's pending restore, leaving it stuck white — and
    // pressing several bulbs quickly is exactly how you identify a light.
    if (identifyTimer.pending && identifyTimer.pending.name !== dev.name) identifyTimer.restore()
    core.enqueueNow([{ dev: dev, hex: "ffffff" }])
    identifyTimer.pending = dev
    identifyTimer.restart()
  }
  /// The light currently mid-flash. Its dot shows white for as long as the light does, so
  /// pressing the bulb visibly does something — the button itself has only a hover state,
  /// and the pointer is already hovering at the moment you click it.
  readonly property string flashingName:
    identifyTimer.pending ? String(identifyTimer.pending.name) : ""

  Timer {
    id: identifyTimer
    interval: 650
    property var pending: null
    function restore() {
      if (pending) core.enqueueNow([{ dev: pending, hex: Devices.colorFor(pending, core.palette) }])
      pending = null
    }
    onTriggered: identifyTimer.restore()
  }

  // Only while the panel is actually on screen. The service holds its own LightsCore and
  // does the broadcasting; an unconditional refresh here meant every theme change ran a
  // second full reload — registry, palette, host resolution, reachability probes — for a
  // panel nobody was looking at.
  Connections {
    target: Commons.Color
    enabled: root.opened
    function onAccentChanged() { refreshTimer.restart() }
  }
  Timer { id: refreshTimer; interval: 1200; onTriggered: core.load() }
  // bgTick also bumps on open so a wallpaper changed by anything else — the background
  // switcher, another session — is not shown stale here.
  onOpenedChanged: if (opened) { root.openRow = -1; root.renamingRow = -1; root.bgTick++; core.load() }
  Component.onCompleted: core.load()

  IpcHandler {
    target: root.ipcTarget
    function toggle(): void { root.toggle() }
    function open(): void { root.open() }
    function close(): void { root.close() }
    function refresh(): string { core.load(); return "ok" }
    function sync(): string { root.resend(); return "ok" }
    function unify(color: string): string { root.unifyTo(color || "border"); return "ok" }
    function spread(): string { root.spread(); return "ok" }
    function rename(from: string, to: string): string {
      for (var i = 0; i < core.devices.length; i++)
        if (core.devices[i].name === from) { root.renameDevice(i, to); return "ok" }
      return "no such device"
    }
    function identify(name: string): string {
      for (var i = 0; i < core.devices.length; i++)
        if (core.devices[i].name === name) { root.identify(core.devices[i]); return "ok" }
      return "no such device"
    }
    function follow(name: string): string {
      for (var i = 0; i < core.devices.length; i++)
        if (core.devices[i].name === name) { root.toggleFollow(i); return "ok" }
      return "no such device"
    }
    function state(): string {
      return JSON.stringify({ theme: core.themeName, border: root.borderHex,
                              devices: core.devices.map(function (d) {
                                return { name: d.name, color: d.color, follow: d.follow,
                                         hex: Devices.colorFor(d, core.palette) } }) })
    }
  }

  // ---- bar ----
  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰛨"
    dimmed: !root.haveDevices
    tooltipText: root.haveDevices
      ? root.followCount + " device" + (root.followCount === 1 ? "" : "s") + " serving the theme"
      : "Theme Lights — no devices configured"
    onPressed: function (buttonCode) {
      if (buttonCode === Qt.RightButton) root.resend()
      else root.toggle()
    }
  }
  Rectangle {
    width: Math.max(5, Style.bar.iconCanvas * 0.4)
    height: width
    radius: width / 2
    // The shell's open-panel mark sits on the slot's inner edge. Top-right clears it
    // on top and right bars; a left bar puts the mark on the right, so move to top-left.
    x: root.vertical && root.bar.position === "left" ? Style.spacing.sm : button.width - width - Style.spacing.sm
    anchors.top: button.top
    anchors.topMargin: Style.spacing.sm
    color: "#" + root.borderHex
    border.width: 1
    border.color: Qt.darker(color, 1.6)
    opacity: root.haveDevices ? 1.0 : 0.4
  }

  // ---- panel ----
  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(300))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)   // as tall as the screen allows

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function (direction) { root.switchPanel(direction) }

      Column {
        id: column
        width: parent.width
        spacing: Style.spacing.xxl

        PanelHero {
          width: parent.width
          title: core.themeName || "Theme Lights"
          // Silent when everything is fine: the rows already show what each device does,
          // so the header only speaks when something needs attention.
          // A config too big to read is refused, not truncated — so it has to say so here,
          // or the user sees an empty list and no reason for it.
          meta: core.registryTooLarge ? "devices.json too large — not loaded"
              : root.registryUnwritable ? "cannot save — check permissions"
              : !root.haveDevices ? "no devices yet"
              : root.troubleCount > 0 ? root.troubleCount + " unreachable"
              : ""
          detail: ""
          foreground: root.fg
          fontFamily: root.fontFamily
          // The theme's wallpaper, beside the theme's name, above the lights wearing the
          // theme's colours — the whole point of the plugin stated in one glance. It rides
          // the hero's trailing slot, which reserves its own space against the labels.
          trailingControl: Rectangle {
            id: wallThumb
            // Landscape, not square: a square crop of a 16:10 wallpaper throws away most
            // of the image and stops reading as a wallpaper at all.
            width: Style.space(60)
            height: Style.space(38)
            // No radius: `clip` clips to the bounding box and not to the rounded shape, so
            // a rounded border ends up sitting against square image corners.
            color: "transparent"
            border.width: 1
            border.color: wallHover.containsMouse ? root.fg : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.3)
            clip: true
            scale: wallHover.containsMouse ? 1.08 : 1.0
            Behavior on scale { NumberAnimation { duration: 110; easing.type: Easing.OutBack } }

            Image {
              anchors.fill: parent
              anchors.margins: 1
              fillMode: Image.PreserveAspectCrop
              // The path is a symlink whose TARGET changes with both the theme and the
              // background, while the URL stays identical — Qt would keep serving the
              // first image it cached. The query string busts it on either change.
              source: "file://" + core.home + "/.local/state/omarchy/current/background?"
                      + core.themeName + "-" + root.bgTick
              sourceSize.width: 200
              sourceSize.height: 128
              asynchronous: true
              cache: false
            }
            // Already looking at the theme, so cycling its wallpaper is the adjacent
            // action; the thumbnail is the control rather than another button.
            MouseArea {
              id: wallHover
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.nextBackground()
            }
            PanelToolTip { text: "Next wallpaper for this theme" }
          }
        }

        // ---- the theme's palette ----
        //
        // Legend and control: the colours in use show at full strength, the rest recede,
        // and clicking one sends the whole room to it.
        Item {
          id: band
          width: parent.width
          height: Style.space(18)
          visible: root.swatches.length > 0

          readonly property real gap: Style.space(3)
          readonly property real cell:
            (band.width - gap * (root.swatches.length - 1)) / Math.max(1, root.swatches.length)

          Row {
            anchors.fill: parent
            spacing: band.gap

            Repeater {
              model: root.swatches

              Rectangle {
                id: seg
                required property var modelData
                readonly property bool inUse: !!root.usedColors[seg.modelData]
                width: band.cell
                height: band.height
                radius: Style.space(2)
                color: "#" + core.palette[seg.modelData]
                // Unused colours recede but must still read AS their colour — this is the
                // theme's palette on display, not just a set of buttons.
                opacity: seg.inUse ? 1.0 : (segHover.containsMouse ? 0.85 : 0.5)
                Behavior on opacity { NumberAnimation { duration: 120 } }

                Rectangle {
                  visible: seg.inUse
                  anchors.horizontalCenter: parent.horizontalCenter
                  anchors.bottom: parent.top
                  anchors.bottomMargin: Style.space(2)
                  width: Style.space(4); height: Style.space(2)
                  radius: height / 2
                  color: root.fg
                  opacity: 0.7
                }
                MouseArea {
                  id: segHover
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.unifyTo(seg.modelData)
                }
                PanelToolTip { text: seg.modelData + " — send every light here" }
              }
            }
          }
        }

        // ---- lights ----
        Column {
          width: parent.width
          spacing: Style.spacing.sm
          visible: root.haveDevices

          Item {
            width: parent.width
            height: header.implicitHeight

            PanelSectionHeader {
              id: header
              width: parent.width
              text: "Devices"
              foreground: root.fg
              fontFamily: root.fontFamily
            }
            Row {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.spacing.md

              // The door to the file. Adding a light is a config edit, so the panel has to
              // say where that happens instead of only naming a path in an empty state the
              // user may never see.
              PanelActionButton {
                iconText: "󰈔"
                tooltipText: "Edit devices.json"
                foreground: root.fg
                fontFamily: root.fontFamily
                onClicked: Quickshell.execDetached(
                  ["omarchy", "launch", "config", "editor", core.registryPath])
              }
              PanelActionButton {
                iconText: "󰄰"
                tooltipText: "Same colour everywhere"
                foreground: root.fg
                fontFamily: root.fontFamily
                onClicked: root.unifyTo("border")
              }
              PanelActionButton {
                iconText: "󰸉"
                tooltipText: "A different theme colour on each light"
                foreground: root.fg
                fontFamily: root.fontFamily
                onClicked: root.spread()
              }
            }
          }

          // Only the LIST scrolls. The theme, the palette band and the room-wide controls
          // stay pinned — losing those off the top is what makes a scrolling panel feel
          // broken, and they are what you reach for most.
          Flickable {
            id: listScroll
            width: parent.width
            // Show every light when the screen has room; scroll only when it does not. A fixed cap hid new lights below the fold.
            readonly property real room: (panel.availableCardHeight > 0 ? panel.availableCardHeight : Style.space(600)) - Style.space(160)
            height: Math.min(listBody.implicitHeight, Math.max(Style.space(200), room))
            contentWidth: width
            contentHeight: listBody.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height

            Column {
              id: listBody
              width: listScroll.width
              spacing: Style.spacing.xxs

              Repeater {
                model: root.devices

                LightRow {
                  id: lightRow
                  required property var modelData
                  required property int index
                  width: listBody.width

                  device: lightRow.modelData
                  palette: core.palette
                  swatches: root.swatches
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  hex: Devices.colorFor(lightRow.modelData, core.palette)
                  failed: root.results[lightRow.modelData.name] === "fail"
                  offline: lightRow.modelData.host !== "" && core.hostUp[lightRow.modelData.host] === false
                  expanded: root.openRow === lightRow.index
                  renaming: root.renamingRow === lightRow.index
                  flashing: root.flashingName === lightRow.modelData.name

                  onPaletteToggled: root.openRow = (root.openRow === lightRow.index ? -1 : lightRow.index)
                  onColorPicked: function (name) { root.assign(lightRow.index, name); root.openRow = -1 }
                  onFollowToggled: root.toggleFollow(lightRow.index)
                  onIdentifyRequested: root.identify(lightRow.modelData)
                  onRenameStarted: root.renamingRow = lightRow.index
                  onRenameSubmitted: function (name) { root.renameDevice(lightRow.index, name); root.renamingRow = -1 }
                  onRenameCancelled: root.renamingRow = -1
                }
              }
            }

            // Content dissolves at the edges instead of being guillotined, and the
            // indicator only exists while there is somewhere to go.
            Rectangle {
              anchors { left: parent.left; right: parent.right; top: parent.top }
              height: Style.space(10)
              z: 2
              visible: listScroll.interactive
              opacity: listScroll.contentY > 2 ? 1 : 0
              Behavior on opacity { NumberAnimation { duration: 140 } }
              gradient: Gradient {
                GradientStop { position: 0.0; color: Commons.Color.popups.background }
                GradientStop { position: 1.0; color: "transparent" }
              }
            }
            Rectangle {
              anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
              height: Style.space(10)
              z: 2
              visible: listScroll.interactive
              opacity: listScroll.contentY < listScroll.contentHeight - listScroll.height - 2 ? 1 : 0
              Behavior on opacity { NumberAnimation { duration: 140 } }
              gradient: Gradient {
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 1.0; color: Commons.Color.popups.background }
              }
            }
            Rectangle {
              anchors.right: parent.right
              width: Style.space(2)
              radius: width / 2
              z: 3
              visible: listScroll.interactive
              color: root.fg
              opacity: listScroll.moving ? 0.5 : 0.16
              Behavior on opacity { NumberAnimation { duration: 200 } }
              height: Math.max(Style.space(18),
                               listScroll.height * (listScroll.height / listScroll.contentHeight))
              y: listScroll.contentHeight <= listScroll.height ? 0
                 : (listScroll.contentY / (listScroll.contentHeight - listScroll.height))
                   * (listScroll.height - height)
            }
          }
        }

        // ---- empty state: a stranger's first launch must explain itself ----
        // The header already says NO DEVICES YET, so this does not repeat it — it explains
        // what a device is and where the file lives, then the block below offers the way in.
        Column {
          width: parent.width
          spacing: Style.spacing.md
          visible: !root.haveDevices

          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            text: "A light is a name and somewhere to send the colour — any HTTP endpoint "
                + "or shell command. Home Assistant, WLED, Hue and ESP32 bridges all work."
            color: root.fg
            opacity: 0.6
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Text {
            width: parent.width
            wrapMode: Text.WrapAnywhere
            text: "~/.config/io.github.williavs.theme-lights/devices.json"
            color: Commons.Color.accent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        // Only while nothing is being driven yet — every device paused, or none at all. Once
        // one is actually serving the theme this disappears: at that point you would talk to
        // your agent directly, and a permanent button would be chrome.
        Column {
          width: parent.width
          spacing: Style.spacing.sm
          visible: root.onboarding

          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            text: root.haveDevices
              ? "Nothing is being driven yet: every entry starts paused. Read what it runs, "
                + "then press ▶ on it — or let your coding agent add and test a device."
              : "Let your coding agent work out the endpoint for your hardware and test it "
                + "against the real device before writing anything."
            color: root.fg
            opacity: 0.6
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Flow {
            width: parent.width
            spacing: Style.spacing.lg

            // The file is the product's real interface, and until a device exists the panel
            // has nothing else to click — the header's file icon lives in the device list,
            // which is hidden precisely when you need it most.
            Button {
              text: "Edit devices.json"
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              foreground: root.fg
              accent: "#" + root.borderHex
              bordered: true
              onClicked: Quickshell.execDetached(
                ["omarchy", "launch", "config", "editor", core.registryPath])
            }
            Button {
              text: "Set up with my agent"
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              foreground: root.fg
              accent: "#" + root.borderHex
              bordered: true
              onClicked: root.setupWithAgent()
            }
            // Launching a fresh agent is the wrong move if you already have one open, which
            // is where most people are. Same prompt, on the clipboard.
            Button {
              text: root.promptCopied ? "Copied" : "Copy prompt"
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              foreground: root.fg
              accent: "#" + root.borderHex
              bordered: true
              onClicked: root.copyAgentPrompt()
            }
          }
        }

        // ponytail: no footer buttons. A light that missed a theme change is fixed by
        // pressing ITS bulb — identify ends by sending that device its correct colour, and
        // you watch it flash, which is the confirmation a bulk "resend" could never give.
      }
    }
  }
}

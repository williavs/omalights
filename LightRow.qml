pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// One light in the list: its colour, its name, and the three things you can do to it.
//
// The interface below is deliberately wide rather than reaching back into the panel. Ten
// inputs and six signals is an honest measure of how much a "row" actually does, and it is
// visible here instead of buried eight levels deep in Panel.qml.
Column {
  id: row

  // ---- inputs ----
  required property var device          // parsed registry entry
  property var palette: ({})            // theme colour name -> hex
  property var swatches: []             // pickable colour names, in display order
  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property string hex: "888888"         // the colour this light resolves to
  property bool failed: false           // last send to it did not succeed
  property bool offline: false          // its host did not answer the last reachability probe
  property bool expanded: false         // palette open beneath it
  property bool renaming: false         // name is being edited in place
  property bool flashing: false         // mid-identify: the light itself is white right now

  // ---- outputs ----
  signal paletteToggled()
  signal colorPicked(string colorName)
  signal followToggled()
  signal identifyRequested()
  signal renameStarted()
  signal renameSubmitted(string newName)
  signal renameCancelled()

  spacing: Style.spacing.xs

  /// What this light follows: what the user says it serves, else its colour, else the theme
  /// values its command reads.
  readonly property string source:
    device.serves ? device.serves
      : device.takesColor ? device.color
      : (device.tokens.length ? (device.tokens.length > 2 ? device.tokens.length + " colours" : device.tokens.join(" + ")) : "whole theme")

  // One line per light. A two-line row cost ~40px each, so six lights filled the panel and
  // everything after them had to be scrolled to.
  Item {
    width: parent.width
    height: Style.space(21)

    // Hover only. Pausing has its own icon: a whole-row click is an invisible gesture for a
    // destructive-looking action.
    MouseArea {
      id: rowHover
      anchors.fill: parent
      hoverEnabled: true
    }
    Rectangle {
      anchors.fill: parent
      anchors.leftMargin: -Style.spacing.sm
      anchors.rightMargin: -Style.spacing.sm
      radius: Style.cornerRadius
      color: Style.hoverFill
      opacity: rowHover.containsMouse || row.expanded ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: 90 } }
    }

    // The dot IS the swatch: it shows what this light will be, and clicking it opens the
    // palette.
    Rectangle {
      id: dot
      width: Style.space(11)
      height: width
      radius: width / 2
      anchors.left: parent.left
      // room for the hover ring, which is wider than the dot
      anchors.leftMargin: Style.space(7)
      anchors.verticalCenter: parent.verticalCenter
      // While the light is flashing white, so is its dot — the press has to show somewhere,
      // and the dot is the one thing on the row that already means "this light's colour".
      color: (row.failed || row.offline) ? "transparent"
        : (row.flashing ? "white" : "#" + row.hex)
      Behavior on color { ColorAnimation { duration: 90 } }
      border.width: row.expanded ? 2 : 1
      border.color: (row.failed || row.offline) ? Commons.Color.urgent
        : (row.expanded ? row.foreground : Qt.darker("#" + row.hex, 1.5))
      opacity: row.device.follow ? 1 : 0.3
      Behavior on opacity { NumberAnimation { duration: 120 } }
      scale: dotHover.containsMouse && row.device.takesColor ? 1.3 : 1.0
      Behavior on scale { NumberAnimation { duration: 110; easing.type: Easing.OutBack } }

      MouseArea {
        id: dotHover
        anchors.fill: parent
        anchors.margins: -Style.spacing.sm
        hoverEnabled: true
        enabled: row.device.takesColor
        cursorShape: Qt.PointingHandCursor
        onClicked: row.paletteToggled()
      }
    }

    // Sibling of the dot, NOT a child: as a child it inherited the 1.3x hover scale and grew
    // past the row on every side, which the scroll container then clipped.
    Rectangle {
      anchors.centerIn: dot
      width: dot.width + Style.space(6)
      height: width
      radius: width / 2
      color: "transparent"
      border.width: 1
      border.color: row.foreground
      opacity: dotHover.containsMouse && row.device.takesColor && !row.expanded ? 0.45 : 0
      Behavior on opacity { NumberAnimation { duration: 110 } }
    }

    // The name edits WHERE IT SITS: clicking swaps the label for a field in the same place,
    // same font, same baseline — no drawer, no dialog.
    Item {
      id: nameSlot
      anchors.left: dot.right
      anchors.leftMargin: Style.spacing.lg
      anchors.right: detail.left
      anchors.rightMargin: Style.spacing.md
      anchors.verticalCenter: parent.verticalCenter
      height: Style.space(17)

      Text {
        id: nameLabel
        // Config-derived text is never rich text: a name is a name, not markup.
        textFormat: Text.PlainText
        anchors.fill: parent
        verticalAlignment: Text.AlignVCenter
        visible: !row.renaming
        text: row.device.name
        color: row.foreground
        elide: Text.ElideRight
        font.family: row.fontFamily
        font.pixelSize: Style.font.bodySmall
        opacity: row.device.follow ? 1 : 0.5
      }
      // Only as wide as the name actually drawn. Filling the slot turned the whole gap
      // between a short name and its detail text into an invisible rename target, so
      // clicking a row anywhere near the middle dropped you into an edit field.
      // contentWidth is the UNELIDED width, hence the clamp.
      MouseArea {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Math.min(nameLabel.contentWidth, nameSlot.width)
        visible: !row.renaming
        cursorShape: Qt.IBeamCursor
        onClicked: row.renameStarted()
      }
      TextField {
        anchors.fill: parent
        visible: row.renaming
        text: row.device.name
        foreground: row.foreground
        accent: "#" + row.hex
        font.family: row.fontFamily
        font.pixelSize: Style.font.bodySmall
        verticalPadding: 0
        horizontalPadding: Style.spacing.xs
        onVisibleChanged: if (visible) { selectAll(); forceActiveFocus() }
        onEditingFinished: if (row.renaming) row.renameSubmitted(text)
        Keys.onEscapePressed: row.renameCancelled()
      }
    }

    Text {
      id: detail
      textFormat: Text.PlainText
      anchors.right: pauseBtn.left
      anchors.rightMargin: Style.spacing.md
      anchors.verticalCenter: parent.verticalCenter
      // Offline is known BEFORE you act on it; failed is only known after a send. Both are
      // worth saying, and neither should be dressed up as a colour name.
      text: !row.device.follow ? "paused"
          : row.failed ? "unreachable"
          : row.offline ? "offline"
          : row.source
      color: row.failed || row.offline ? Commons.Color.urgent : row.foreground
      elide: Text.ElideRight
      font.family: row.fontFamily
      font.pixelSize: Style.font.caption
      opacity: row.failed || row.offline || !row.device.follow ? 0.85 : 0.45
    }

    PanelActionButton {
      id: pauseBtn
      anchors.right: bulb.left
      anchors.rightMargin: Style.spacing.xs
      anchors.verticalCenter: parent.verticalCenter
      iconText: row.device.follow ? "󰏤" : "󰐊"
      tooltipText: row.device.follow ? "Stop driving " + row.device.name
                                     : "Resume " + row.device.name
      foreground: row.foreground
      fontFamily: row.fontFamily
      // A paused light keeps its control visible: it is the only way back.
      opacity: rowHover.containsMouse || !row.device.follow ? 1 : 0.25
      Behavior on opacity { NumberAnimation { duration: 90 } }
      onClicked: row.followToggled()
    }

    PanelActionButton {
      id: bulb
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      visible: row.device.takesColor
      iconText: "󰌵"
      tooltipText: "Flash " + row.device.name + " to identify it"
      foreground: row.foreground
      fontFamily: row.fontFamily
      opacity: rowHover.containsMouse || row.flashing ? 1 : 0.25
      Behavior on opacity { NumberAnimation { duration: 90 } }
      onClicked: row.identifyRequested()
    }
  }

  // Inline palette — expands under the light it belongs to, so there is no floating popover
  // to position or dismiss.
  Flow {
    width: parent.width - Style.space(22)
    x: Style.space(22)
    spacing: Style.spacing.md
    visible: row.expanded
    bottomPadding: Style.spacing.sm

    Repeater {
      model: row.swatches

      Rectangle {
        id: chip
        required property var modelData
        width: Style.space(16)
        height: width
        radius: width / 2
        color: "#" + row.palette[chip.modelData]
        border.width: row.device.color === chip.modelData ? 2 : 1
        border.color: row.device.color === chip.modelData
          ? row.foreground : Qt.darker(chip.color, 1.5)
        scale: chipHover.containsMouse ? 1.18 : 1.0
        Behavior on scale { NumberAnimation { duration: 90 } }

        MouseArea {
          id: chipHover
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: row.colorPicked(chip.modelData)
        }
        PanelToolTip { text: chip.modelData }
      }
    }
  }
}

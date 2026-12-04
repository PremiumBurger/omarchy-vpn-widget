import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// VPN bar widget: one icon for every NetworkManager VPN profile, whatever the
// protocol (OpenVPN, WireGuard, OpenConnect, ...). The popup lists all
// profiles with an on/off switch each.
//
//   left   = popup
//   right  = quick toggle: disconnect all active VPNs, or connect the most
//            recently used one when none is up
//   middle = refresh
Panel {
  id: root
  moduleName: "io.github.premiumburger.vpn"
  ipcTarget: "io.github.premiumburger.vpn"
  manageIpc: false

  readonly property string helperPath: String(Qt.resolvedUrl("vpn-state.py")).replace(/^file:\/\//, "")

  property bool available: true
  property var connections: []
  property string busyUuid: ""
  property string busyAction: ""      // "up" | "down"
  property string busyName: ""
  property string lastError: ""
  property int cursorIndex: 0
  property bool cursorActive: false

  readonly property string glyphOn: String.fromCodePoint(0xF099D)   // nf-md-shield_lock
  readonly property string glyphOff: String.fromCodePoint(0xF099E)  // nf-md-shield_off
  readonly property string glyphRow: String.fromCodePoint(0xF033E)  // nf-md-lock

  readonly property var activeConnections: Model.active(connections)
  readonly property bool anyUp: activeConnections.length > 0
  readonly property bool anyBusy: busyUuid !== "" || connections.some(Model.isBusy)
  readonly property bool hideWhenEmpty: setting("hideWhenEmpty", false) === true
  readonly property int refreshIntervalSec: Math.max(5, Number(setting("refreshIntervalSec", 30)) || 30)

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string summaryText: {
    if (!available) return strings.t("nmMissing")
    if (connections.length === 0) return strings.t("noProfiles")
    if (activeConnections.length === 1) return strings.t("connectedOne").arg(activeConnections[0].name)
    if (activeConnections.length > 1)
      return strings.tn("connectedMany", activeConnections.length).arg(Commons.I18n.formatNumber(activeConnections.length))
    return strings.t("notConnected")
  }

  readonly property string tooltipText: anyUp
    ? strings.t("tooltipOn").arg(activeConnections.map(function(c) { return c.name }).join(", "))
    : strings.t("tooltipOff")

  visible: !(hideWhenEmpty && available && connections.length === 0)
  implicitWidth: visible ? button.implicitWidth : 0
  implicitHeight: button.implicitHeight

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- state -------------------------------------------------------------

  function refresh() {
    if (stateProc.running) { refreshAgain = true; return }
    stateProc.running = true
  }
  property bool refreshAgain: false

  function setConnection(conn, up) {
    if (!conn || busyUuid !== "") return
    lastError = ""
    busyUuid = conn.uuid
    busyName = conn.name
    busyAction = up ? "up" : "down"
    actionProc.command = Model.command(conn, up)
    actionProc.running = true
  }

  function setByName(name, up) {
    var conn = connections.find(function(c) { return c.name === name })
    if (!conn) return "unknown: " + name
    if (busyUuid !== "") return "busy"
    setConnection(conn, up)
    return "ok"
  }

  function toggleConnection(conn) {
    if (conn) setConnection(conn, !Model.isUp(conn))
  }

  function quickToggle() {
    if (busyUuid !== "") return
    if (anyUp) {
      // Several may be up; take them down one after another.
      setConnection(activeConnections[0], false)
      pendingQuickDown = activeConnections.length > 1
    } else {
      setConnection(Model.quickTarget(connections), true)
    }
  }
  property bool pendingQuickDown: false

  function selected() {
    return connections.length > 0 ? connections[Math.max(0, Math.min(cursorIndex, connections.length - 1))] : null
  }

  function moveCursor(dy) {
    if (connections.length === 0) return
    cursorActive = true
    cursorIndex = Math.max(0, Math.min(connections.length - 1, cursorIndex + dy))
  }

  onConnectionsChanged: if (cursorIndex >= connections.length) cursorIndex = Math.max(0, connections.length - 1)

  onOpenedChanged: if (opened) {
    cursorActive = false
    refresh()
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }

  Component.onCompleted: refresh()

  Process {
    id: stateProc
    command: ["python3", "-I", root.helperPath]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var doc = Model.parse(text)
        if (!doc) return
        root.available = doc.available
        root.connections = doc.connections
      }
    }
    onExited: if (root.refreshAgain) { root.refreshAgain = false; Qt.callLater(root.refresh) }
  }

  Process {
    id: actionProc
    stderr: StdioCollector {
      id: actionErr
      waitForEnd: true
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        var msg = Model.errorText(actionErr.text)
        root.lastError = strings.t("failed").arg(root.busyName).arg(msg || ("exit " + exitCode))
        root.pendingQuickDown = false
      }
      root.busyUuid = ""
      root.busyAction = ""
      root.busyName = ""
      root.refresh()
      if (root.pendingQuickDown) quickDownTimer.restart()
    }
  }

  // Gives the refresh a moment to land before taking down the next VPN.
  Timer {
    id: quickDownTimer
    interval: 400
    onTriggered: {
      root.pendingQuickDown = false
      if (root.anyUp) root.quickToggle()
    }
  }

  // NetworkManager pushes every connection change here, so the icon follows
  // VPNs toggled from anywhere (nmcli, other tools) without polling.
  Process {
    id: monitorProc
    command: ["nmcli", "monitor"]
    running: true
    stdout: SplitParser { onRead: function(line) { debounce.restart() } }
    onExited: monitorRestart.restart()
  }

  Timer { id: monitorRestart; interval: 5000; onTriggered: monitorProc.running = true }
  Timer { id: debounce; interval: 300; onTriggered: root.refresh() }

  // Fallback in case the monitor misses something; faster while a VPN is
  // still connecting or disconnecting. NetBird runs its own daemon outside
  // NetworkManager, so with NetBird present poll at least every 10 s.
  Timer {
    interval: root.anyBusy ? 1000
      : (Model.hasBackend(root.connections, "netbird") ? Math.min(10, root.refreshIntervalSec) : root.refreshIntervalSec) * 1000
    running: true
    repeat: true
    onTriggered: root.refresh()
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { root.refresh(); return "ok" }
    function quickToggle(): string { root.quickToggle(); return "ok" }
    function connect(name: string): string { return root.setByName(name, true) }
    function disconnect(name: string): string { return root.setByName(name, false) }
    function status(): string { return root.tooltipText }
  }

  // ---- bar icon ----------------------------------------------------------

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.anyUp ? root.glyphOn : root.glyphOff
    dimmed: !root.anyUp
    tooltipText: root.tooltipText
    opacity: root.anyBusy ? 0.6 : 1.0
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) root.quickToggle()
      else if (buttonCode === Qt.MiddleButton) root.refresh()
      else root.toggle()
    }
  }

  // ---- popup -------------------------------------------------------------

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(520))

    content: PanelKeyCatcher {
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        root.moveCursor(dy)
      }
      onActivateRequested: if (root.cursorActive) root.toggleConnection(root.selected())
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") root.refresh()
      }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: flick.width
          spacing: Style.space(12)

          PanelHero {
            width: parent.width
            title: strings.t("title")
            meta: root.summaryText
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconOpacity: root.anyUp ? 1.0 : 0.5
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: root.anyUp ? root.glyphOn : root.glyphOff
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
              }
            }
          }

          PlainText {
            visible: root.lastError !== ""
            width: parent.width
            text: root.lastError
            color: root.urgent
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          PlainText {
            visible: root.available && root.connections.length === 0
            width: parent.width
            text: strings.t("noProfilesHelp")
            color: root.dim
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          PanelSeparator {
            visible: root.connections.length > 0
            foreground: root.foreground
          }

          Column {
            id: rows
            visible: root.connections.length > 0
            width: parent.width
            spacing: Style.space(6)

            Repeater {
              model: root.connections
              ConnectionRow {
                required property var modelData
                required property int index
                width: rows.width
                conn: modelData
                rowIndex: index
              }
            }
          }
        }
      }
    }
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  component ConnectionRow: CursorSurface {
    id: row
    property var conn: null
    property int rowIndex: 0
    readonly property bool up: Model.isUp(conn)
    readonly property bool busy: (conn && root.busyUuid === conn.uuid) || Model.isBusy(conn)
    readonly property string stateText: {
      if (conn && root.busyUuid === conn.uuid)
        return strings.t(root.busyAction === "up" ? "state.activating" : "state.deactivating")
      return strings.t(Model.stateKey(conn))
    }

    hasCursor: root.cursorActive && root.cursorIndex === rowIndex
    current: up
    foreground: root.foreground
    implicitHeight: rowLayout.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: { root.cursorActive = true; root.cursorIndex = row.rowIndex }
      onClicked: root.toggleConnection(row.conn)
    }

    RowLayout {
      id: rowLayout
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(4)
      spacing: Style.space(8)

      PlainText {
        text: root.glyphRow
        font.pixelSize: Style.font.icon
        opacity: row.up ? 1.0 : 0.55
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)

        PlainText {
          Layout.fillWidth: true
          text: row.conn ? row.conn.name : ""
        }

        PlainText {
          Layout.fillWidth: true
          text: {
            // Once up, the switch already says "connected": show the address instead.
            var parts = [Model.kindLabel(row.conn ? row.conn.kind : "")]
            parts.push(row.up && !row.busy && row.conn.address ? row.conn.address.split("/")[0] : row.stateText)
            if (row.up && row.conn.backend === "netbird" && row.conn.peersTotal > 0)
              parts.push(strings.t("peers").arg(row.conn.peersConnected).arg(row.conn.peersTotal))
            return parts.join(" · ")
          }
          color: root.dim
          font.pixelSize: Style.font.caption
        }
      }

      ToggleSwitch {
        id: rowSwitch
        checked: row.up || (row.busy && root.busyAction === "up")
        busy: row.busy
        hasCursor: false
        cursorRing: false
        foreground: root.foreground
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) { root.cursorActive = true; root.cursorIndex = row.rowIndex } }
        onToggled: root.toggleConnection(row.conn)

        PanelToolTip {
          visible: rowSwitch.containsMouse
          text: row.up ? strings.t("disconnect") : strings.t("connect")
          fontFamily: root.fontFamily
        }
      }
    }
  }
}

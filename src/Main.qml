import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts
import "Style.js" as S
import "Format.js" as F

ApplicationWindow {
    id: win
    width: 1440
    height: 940
    minimumWidth: 1040
    minimumHeight: 680
    visible: true
    title: host ? qsTr("auspex — %1").arg(host.hello.host || host.name) : "auspex"
    color: S.window

    Material.theme: Material.Dark
    Material.accent: theme.accent
    // No Material.roundedScale: it arrived in Qt 6.5, Ubuntu 24.04 ships
    // 6.4, and it doesn't reach child controls anyway; panels and dialogs
    // draw their own corners from theme.radius.

    readonly property var host: backend.current
    readonly property var sample: host ? host.sample : ({})
    readonly property bool hasData: host && host.sample && host.sample.cpu !== undefined
    property bool helpVisible: false
    property string page: startPage
    readonly property var pages: [
        { id: "overview", label: qsTr("Overview"), key: "O" },
        { id: "cpu", label: qsTr("CPU"), key: "C" },
        { id: "gpu", label: qsTr("GPU"), key: "G" },
        { id: "history", label: qsTr("History"), key: "H" }
    ]

    property real now: Date.now()

    Timer { interval: 1000; running: true; repeat: true; onTriggered: win.now = Date.now() }
    // AUSPEX_SCREENSHOT_SIZE=944x504 checks the layout at a tiled size.
    Component.onCompleted: {
        var size = screenshotSize.split("x")
        if (size.length === 2) { win.minimumWidth = 0; win.minimumHeight = 0; win.width = +size[0]; win.height = +size[1] }
        if (startDialog === "add") addDialog.openFresh()
        else if (startDialog === "elevate" && backend.current) elevateDialog.openFor(backend.current)
    }

    Shortcut { sequence: "?"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: win.helpVisible = !win.helpVisible }
    Shortcut { sequence: "Esc"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: if (win.helpVisible) win.helpVisible = false; else win.page = "overview" }
    Shortcut { sequence: "O"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: win.page = "overview" }
    Shortcut { sequence: "C"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: win.page = "cpu" }
    Shortcut { sequence: "G"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: win.page = "gpu" }
    Shortcut { sequence: "H"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: win.page = "history" }
    // On the history page: range, zoom, pan and export.
    Shortcut { sequence: "["; context: Qt.ApplicationShortcut; enabled: win.page === "history" && !addDialog.visible && !elevateDialog.visible; onActivated: historyView.setRange(historyView.rangeIndex - 1) }
    Shortcut { sequence: "]"; context: Qt.ApplicationShortcut; enabled: win.page === "history" && !addDialog.visible && !elevateDialog.visible; onActivated: historyView.setRange(historyView.rangeIndex + 1) }
    Shortcut { sequence: "Backspace"; context: Qt.ApplicationShortcut; enabled: win.page === "history" && !addDialog.visible && !elevateDialog.visible; onActivated: historyView.zoomOut() }
    Shortcut { sequence: "Left"; context: Qt.ApplicationShortcut; enabled: win.page === "history" && !addDialog.visible && !elevateDialog.visible; onActivated: historyView.pan(-1) }
    Shortcut { sequence: "Right"; context: Qt.ApplicationShortcut; enabled: win.page === "history" && !addDialog.visible && !elevateDialog.visible; onActivated: historyView.pan(1) }
    Shortcut { sequence: "E"; context: Qt.ApplicationShortcut; enabled: win.page === "history" && !addDialog.visible && !elevateDialog.visible; onActivated: historyView.exportCsv() }
    Shortcut {
        sequence: "Tab"; context: Qt.ApplicationShortcut
        enabled: !addDialog.visible && !elevateDialog.visible
        onActivated: {
            var ids = win.pages.map(function (p) { return p.id })
            win.page = ids[(ids.indexOf(win.page) + 1) % ids.length]
        }
    }
    Shortcut { sequence: "Q"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: Qt.quit() }
    Shortcut { sequence: "Space"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: if (win.host) win.host.paused = !win.host.paused }
    Shortcut { sequence: "R"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: if (win.host) win.host.reconnect() }
    Shortcut { sequence: "S"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: processes.cycleSort() }
    Shortcut { sequence: "J"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: backend.currentIndex = (backend.currentIndex + 1) % backend.hosts.length }
    Shortcut { sequence: "K"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible; onActivated: backend.currentIndex = (backend.currentIndex + backend.hosts.length - 1) % backend.hosts.length }
    // Ctrl+1–9 picks a host (Qt maps Ctrl to Cmd on macOS). Super+1–9 is
    // registered too, but Hyprland on Omarchy keeps Super+number for
    // workspaces, so it only reaches auspex on desktops that leave it free.
    Repeater {
        model: 9
        delegate: Item {
            required property int index
            Shortcut {
                sequences: ["Ctrl+" + (index + 1), "Meta+" + (index + 1)]
                context: Qt.ApplicationShortcut
                enabled: index < backend.hosts.length
                onActivated: backend.currentIndex = index
            }
        }
    }
    Shortcut { sequence: "Ctrl+N"; context: Qt.ApplicationShortcut; onActivated: addDialog.openFresh() }

    function statusColor(h) {
        if (!h) return S.faint
        if (h.status === "live") return h.paused ? S.warn : S.good
        if (h.status === "error" || h.status === "stale") return S.bad
        return S.warn
    }
    function statusText(h) {
        if (!h) return ""
        if (h.status === "live") return h.paused ? qsTr("paused") : qsTr("live")
        if (h.status === "connecting") return qsTr("connecting")
        if (h.status === "stale") return qsTr("stale")
        if (h.status === "error") return qsTr("disconnected")
        return qsTr("idle")
    }

    // Right-to-left languages mirror the window; the Translator sets the
    // application's layout direction.
    Item {
        id: page
        anchors.fill: parent
        LayoutMirroring.enabled: Qt.application.layoutDirection === Qt.RightToLeft
        LayoutMirroring.childrenInherit: true

        RowLayout {
            anchors.fill: parent
            spacing: 0

            // ---------------------------------------------------- sidebar
            Rectangle {
                Layout.fillHeight: true
                Layout.preferredWidth: 220
                color: "#121215"
                Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: S.border }

                ColumnLayout {
                    anchors { fill: parent; margins: 14 }
                    spacing: 6

                    RowLayout {
                        spacing: 10
                        Layout.bottomMargin: 14
                        Rectangle {
                            width: 26; height: 26; radius: 13
                            color: "transparent"
                            border.color: theme.accent
                            border.width: 3
                            Rectangle { anchors.centerIn: parent; width: 8; height: 8; radius: 4; color: theme.accent }
                        }
                        PlainText { text: "auspex"; color: S.text; font.pixelSize: 20; font.weight: Font.Bold; font.letterSpacing: 1 }
                    }

                    PlainText { text: qsTr("Views"); color: S.dim; font.pixelSize: 11; font.weight: Font.DemiBold; Layout.bottomMargin: 2 }
                    Repeater {
                        model: win.pages
                        delegate: Rectangle {
                            id: pageRow
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.preferredHeight: 32
                            radius: Math.min(6, theme.radius)
                            color: win.page === modelData.id ? Qt.rgba(1, 1, 1, 0.06) : pageHover.hovered ? Qt.rgba(1, 1, 1, 0.03) : "transparent"
                            HoverHandler { id: pageHover; cursorShape: Qt.PointingHandCursor }
                            TapHandler { onTapped: win.page = pageRow.modelData.id }
                            Rectangle {
                                visible: win.page === pageRow.modelData.id
                                width: 3; height: 16; radius: 1.5
                                anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                                color: theme.accent
                            }
                            RowLayout {
                                anchors { fill: parent; leftMargin: 12; rightMargin: 10 }
                                PlainText {
                                    text: pageRow.modelData.label
                                    color: win.page === pageRow.modelData.id ? S.text : S.dim
                                    font.pixelSize: 13
                                    font.weight: win.page === pageRow.modelData.id ? Font.DemiBold : Font.Normal
                                    Layout.fillWidth: true
                                }
                                PlainText { text: pageRow.modelData.key; color: S.faint; font.pixelSize: 11 }
                            }
                        }
                    }

                    PlainText { text: qsTr("Hosts"); color: S.dim; font.pixelSize: 11; font.weight: Font.DemiBold; Layout.bottomMargin: 2; Layout.topMargin: 16 }
                    Repeater {
                        model: backend.hosts
                        delegate: Rectangle {
                            id: hostRow
                            required property var modelData
                            required property int index
                            Layout.fillWidth: true
                            Layout.preferredHeight: 44
                            radius: Math.min(6, theme.radius)
                            color: backend.currentIndex === index ? Qt.rgba(1, 1, 1, 0.06) : hover.hovered ? Qt.rgba(1, 1, 1, 0.03) : "transparent"
                            border.color: backend.currentIndex === index ? theme.accent : "transparent"
                            HoverHandler { id: hover }
                            TapHandler { onTapped: backend.currentIndex = hostRow.index }
                            // Right-click: watch this host as root, or stop.
                            TapHandler {
                                acceptedButtons: Qt.RightButton
                                onTapped: function (point) { hostMenu.popup(); hostMenu.target = hostRow.modelData }
                            }
                            RowLayout {
                                anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                spacing: 10
                                Rectangle { width: 9; height: 9; radius: 4.5; color: win.statusColor(hostRow.modelData) }
                                ColumnLayout {
                                    spacing: 0
                                    Layout.fillWidth: true
                                    RowLayout {
                                        spacing: 6
                                        Layout.fillWidth: true
                                        PlainText { text: hostRow.modelData.name; color: S.text; font.pixelSize: 13; font.weight: Font.DemiBold; elide: Text.ElideRight; Layout.fillWidth: true }
                                        Rectangle {
                                            visible: hostRow.modelData.elevated
                                            implicitWidth: rootTag.implicitWidth + 8; implicitHeight: 15
                                            radius: Math.min(3, theme.radius)
                                            color: "transparent"; border.color: S.warn
                                            PlainText { id: rootTag; anchors.centerIn: parent; text: qsTr("root"); color: S.warn; font.pixelSize: 10 }
                                        }
                                    }
                                    PlainText {
                                        text: hostRow.modelData.status === "live" && hostRow.modelData.sample.cpu
                                              ? qsTr("CPU %1 · GPU %2").arg(F.pct(hostRow.modelData.sample.cpu.util)).arg(F.pct(hostRow.modelData.sample.gpu ? hostRow.modelData.sample.gpu.busy : null))
                                              : win.statusText(hostRow.modelData)
                                        color: S.dim; font.pixelSize: 11
                                    }
                                }
                                PlainText {
                                    visible: !hover.hovered || backend.hosts.length < 2
                                    text: hostRow.index < 9 ? qsTr("Ctrl %1").arg(hostRow.index + 1) : ""
                                    color: S.faint; font.pixelSize: 10
                                }
                                PlainText {
                                    visible: hover.hovered && backend.hosts.length > 1
                                    text: "×"
                                    color: removeHover.hovered ? S.bad : S.dim
                                    font.pixelSize: 18
                                    HoverHandler { id: removeHover; cursorShape: Qt.PointingHandCursor }
                                    TapHandler { onTapped: backend.removeHost(hostRow.index) }
                                    ToolTip.visible: removeHover.hovered
                                    ToolTip.text: qsTr("Remove from dashboard")
                                }
                            }
                        }
                    }

                    Rectangle {
                        id: addButton
                        Layout.fillWidth: true
                        Layout.preferredHeight: 52
                        Layout.topMargin: 4
                        radius: Math.min(6, theme.radius)
                        color: addHover.hovered ? Qt.rgba(1, 1, 1, 0.05) : "transparent"
                        border.color: addHover.hovered ? theme.accent : S.border
                        border.width: 1
                        HoverHandler { id: addHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: addDialog.openFresh() }
                        PlainText {
                            anchors.centerIn: parent
                            text: "+"
                            color: addHover.hovered ? theme.accent : S.dim
                            font.pixelSize: 34
                            font.weight: Font.Light
                        }
                        ToolTip.visible: addHover.hovered
                        ToolTip.delay: 400
                        ToolTip.text: qsTr("Add a host (Ctrl+N)")
                    }

                    // Alerts are things worth looking up from a render for.
                    PlainText {
                        text: qsTr("Alerts")
                        color: S.dim; font.pixelSize: 11; font.weight: Font.DemiBold
                        Layout.topMargin: 18
                        visible: alerts.count > 0
                    }
                    Repeater {
                        id: alerts
                        model: {
                            var list = []
                            if (!win.hasData) return list
                            var t = win.sample.throttling || []
                            for (var i = 0; i < t.length; i++) list.push(qsTr("Throttling: %1").arg(t[i]))
                            var c = win.sample.cpu || {}, g = win.sample.gpu || {}, m = win.sample.memory || {}
                            // Heat warnings that don't slow anything down, like a Jetson's hot-surface alert.
                            var w = g.warnings || []
                            for (var k = 0; k < w.length; k++) list.push(qsTranslate("Warning", w[k]))
                            if (c.temp_c >= 95) list.push(qsTr("CPU at %1").arg(F.temp(c.temp_c)))
                            if (g.temp_c >= 95) list.push(qsTr("GPU at %1").arg(F.temp(g.temp_c)))
                            if (m.gtt_total && m.gtt_used / m.gtt_total > 0.9) list.push(qsTr("GPU memory over 90%"))
                            if (m.total && m.available / m.total < 0.05) list.push(qsTr("Memory almost full"))
                            if (m.swap_used > 1073741824) list.push(qsTr("Swapping %1").arg(F.bytes(m.swap_used)))
                            return list
                        }
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 8
                            PlainText { text: "⚠"; color: S.warn; font.pixelSize: 12 }
                            PlainText { text: modelData; color: S.warn; font.pixelSize: 12; wrapMode: Text.Wrap; Layout.fillWidth: true }
                        }
                    }

                    Item { Layout.fillHeight: true }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        PlainText { text: qsTr("? for shortcuts"); color: S.faint; font.pixelSize: 11 }
                        Item { Layout.fillWidth: true }
                        // Set from the PKGBUILD's pkgver in main.cpp.
                        PlainText { text: "v" + Qt.application.version; color: S.faint; font.pixelSize: 11 }
                    }
                }
            }

            // ---------------------------------------------------- overview
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 0

                // Header
                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 64
                    Layout.leftMargin: 20
                    Layout.rightMargin: 20
                    spacing: 14
                    ColumnLayout {
                        spacing: 1
                        PlainText { text: win.page === "cpu" ? qsTr("CPU") : win.page === "gpu" ? qsTr("GPU") : win.page === "history" ? qsTr("History") : qsTr("Overview"); color: S.text; font.pixelSize: 22; font.weight: Font.DemiBold }
                        PlainText {
                            text: win.host && win.host.hello.cpu_model
                                  ? [win.host.hello.host, win.host.hello.cpu_model, win.host.hello.npu ? qsTr("NPU") : ""].filter(function (s) { return s }).join("  ·  ")
                                  : (win.host ? win.host.name : "")
                            color: S.dim; font.pixelSize: 12
                        }
                    }
                    Item { Layout.fillWidth: true }
                    PlainText {
                        visible: win.hasData
                        text: qsTr("up %1").arg(F.duration(win.sample.uptime))
                        color: S.dim; font.pixelSize: 12
                    }
                    Rectangle {
                        Layout.preferredHeight: 26
                        Layout.preferredWidth: pill.implicitWidth + 22
                        radius: Math.min(13, theme.radius > 0 ? 13 : 0)
                        color: Qt.rgba(1, 1, 1, 0.05)
                        border.color: S.border
                        RowLayout {
                            id: pill
                            anchors.centerIn: parent
                            spacing: 7
                            Rectangle { width: 8; height: 8; radius: 4; color: win.statusColor(win.host) }
                            PlainText { text: win.statusText(win.host); color: S.text; font.pixelSize: 12 }
                        }
                    }
                }

                // Panels. Hyprland tiles windows below their minimum size, so
                // the page scrolls rather than squeezing panels shut.
                Flickable {
                    id: scroller
                    visible: win.hasData && win.page === "overview"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: width
                    contentHeight: Math.max(height, 1040)
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                GridLayout {
                    id: grid
                    x: 20
                    width: scroller.width - 40
                    height: scroller.contentHeight
                    columns: 2
                    columnSpacing: 12
                    rowSpacing: 12

                    CpuPanel {
                        host: win.host
                        drillable: true
                        onOpened: win.page = "cpu"
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        Layout.preferredHeight: 310
                        Layout.maximumHeight: 310
                    }
                    GpuPanel {
                        host: win.host
                        drillable: true
                        onOpened: win.page = "gpu"
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        Layout.preferredHeight: 310
                        Layout.maximumHeight: 310
                    }
                    MemoryPanel {
                        id: memoryPanel
                        host: win.host
                        Layout.columnSpan: 2
                        Layout.fillWidth: true
                        // A discrete card adds a VRAM bar under the RAM bar.
                        Layout.preferredHeight: memoryPanel.unified ? 150 : 184
                        Layout.maximumHeight: memoryPanel.unified ? 150 : 184
                    }
                    SmallPanels {
                        host: win.host
                        Layout.columnSpan: 2
                        Layout.fillWidth: true
                        Layout.preferredHeight: 128
                        Layout.maximumHeight: 128
                    }
                    ProcessTable {
                        id: processes
                        host: win.host
                        Layout.columnSpan: 2
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumHeight: 230
                    }
                }
                }

                CpuDetails {
                    visible: win.hasData && win.page === "cpu"
                    host: win.host
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                }
                GpuDetails {
                    visible: win.hasData && win.page === "gpu"
                    host: win.host
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                }

                // History is on disk, so it shows whether or not the host is up.
                HistoryView {
                    id: historyView
                    visible: win.page === "history"
                    host: win.host
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                }

                // Shown until the first sample arrives, and after a failure.
                Item {
                    visible: !win.hasData && win.page !== "history"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    ColumnLayout {
                        anchors.centerIn: parent
                        width: Math.min(560, parent.width - 40)
                        spacing: 10
                        BusyIndicator { Layout.alignment: Qt.AlignHCenter; running: win.host && win.host.status === "connecting" }
                        PlainText {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: !win.host ? "" : win.host.status === "error" ? qsTr("Can't reach %1").arg(win.host.name) : qsTr("Connecting to %1…").arg(win.host.name)
                            color: S.text; font.pixelSize: 18; font.weight: Font.DemiBold
                        }
                        PlainText {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            visible: win.host && win.host.error !== ""
                            text: win.host ? win.host.error : ""
                            color: S.bad; font.pixelSize: 13; font.family: "monospace"
                        }
                        PlainText {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            visible: win.host && win.host.status === "error"
                            text: qsTr("auspex runs its agent with “ssh %1 python3”, so this machine needs key-based SSH access and the other one needs Python 3. Retrying on its own; press R to retry now.").arg(win.host ? win.host.name : "")
                            color: S.dim; font.pixelSize: 12
                        }
                    }
                }

                // Footer
                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 34
                    Layout.leftMargin: 20
                    Layout.rightMargin: 20
                    spacing: 16
                    PlainText {
                        text: win.hasData
                              ? qsTr("Agent sampling every %1 s · %2 ms per sample · updated %3 s ago")
                                    .arg(F.num(win.host.hello.interval || 1, 0))
                                    .arg(F.num(win.sample.cost_ms, 0))
                                    .arg(F.num(Math.max(0, (win.now - win.host.lastUpdate) / 1000), 0))
                              : ""
                        color: S.faint; font.pixelSize: 11
                    }
                    Item { Layout.fillWidth: true }
                    PlainText {
                        text: win.host && win.host.paused ? qsTr("Paused · Space resumes") : qsTr("Space pauses")
                        color: win.host && win.host.paused ? S.warn : S.faint
                        font.pixelSize: 11
                    }
                }
            }
        }

        // ---------------------------------------------------- add host
        Menu {
            id: hostMenu
            property var target: null
            Material.theme: Material.Dark
            Material.accent: theme.accent
            MenuItem {
                text: hostMenu.target && hostMenu.target.elevated ? qsTr("Stop watching as root") : qsTr("Watch as root…")
                onTriggered: {
                    if (hostMenu.target.elevated) hostMenu.target.dropElevation()
                    else elevateDialog.openFor(hostMenu.target)
                }
            }
            MenuItem {
                text: qsTr("Reconnect")
                onTriggered: hostMenu.target.reconnect()
            }
        }

        // The sudo password for one host. It goes to sudo over the same ssh
        // connection and is kept in memory for this session only.
        Dialog {
            id: elevateDialog
            property var target: null
            anchors.centerIn: parent
            width: 480
            modal: true
            title: target ? qsTr("Watch %1 as root").arg(target.name) : ""
            Material.theme: Material.Dark
            Material.accent: theme.accent
            Material.background: S.panelRaised
            background: Rectangle { color: S.panelRaised; border.color: S.border; radius: theme.radius }
            header: PlainText {
                text: elevateDialog.title
                color: S.text; font.pixelSize: 18; font.weight: Font.DemiBold
                leftPadding: 24; topPadding: 20; bottomPadding: 6
            }
            function openFor(host) {
                target = host
                passwordField.text = ""
                open()
                passwordField.forceActiveFocus()
            }
            function submit() {
                if (!target || passwordField.text === "") return
                target.elevate(passwordField.text)
                passwordField.text = ""
            }
            // Closes once sudo accepts; stays open with the reason if not.
            Connections {
                target: elevateDialog.target
                function onElevationChanged() {
                    if (elevateDialog.visible && elevateDialog.target.elevated) elevateDialog.close()
                }
            }
            onClosed: passwordField.text = ""
            ColumnLayout {
                width: parent.width
                spacing: 10
                TextField {
                    id: passwordField
                    Layout.fillWidth: true
                    echoMode: TextInput.Password
                    placeholderText: qsTr("sudo password on this host")
                    enabled: !(elevateDialog.target && elevateDialog.target.elevating)
                    onAccepted: elevateDialog.submit()
                }
                PlainText {
                    Layout.fillWidth: true
                    visible: elevateDialog.target && elevateDialog.target.elevating
                    text: qsTr("Checking with sudo…")
                    color: S.dim; font.pixelSize: 12
                }
                PlainText {
                    Layout.fillWidth: true
                    visible: elevateDialog.target && !elevateDialog.target.elevating && elevateDialog.target.elevationError !== ""
                    text: elevateDialog.target ? elevateDialog.target.elevationError : ""
                    color: S.bad; font.pixelSize: 12; wrapMode: Text.Wrap
                }
                PlainText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    color: S.dim; font.pixelSize: 12
                    text: qsTr("The agent runs through sudo, which opens what only root can read: power and clocks on a Mac (powermetrics), Intel's RAPL power, and every user's GPU use. The password goes to sudo over this host's ssh connection, is kept in memory until you quit or stop, and is never saved. A wrong password counts as one failed sudo attempt.")
                }
            }
            footer: DialogButtonBox {
                Material.background: "transparent"
                Button { text: qsTr("Cancel"); flat: true; DialogButtonBox.buttonRole: DialogButtonBox.RejectRole }
                Button {
                    text: qsTr("Watch as root")
                    highlighted: true
                    enabled: passwordField.text !== "" && !(elevateDialog.target && elevateDialog.target.elevating)
                    DialogButtonBox.buttonRole: DialogButtonBox.ActionRole
                    onClicked: elevateDialog.submit()
                }
            }
        }

        Dialog {
            id: addDialog
            anchors.centerIn: parent
            width: 460
            modal: true
            title: qsTr("Add a host")
            // Popups do not inherit these from the window.
            Material.theme: Material.Dark
            Material.accent: theme.accent
            Material.background: S.panelRaised
            property string error: ""

            // A plain card like the panels, rather than Material's elevated
            // surface, so it matches the window and draws the same anywhere.
            background: Rectangle {
                color: S.panelRaised
                border.color: S.border
                radius: theme.radius
            }
            header: PlainText {
                text: addDialog.title
                color: S.text
                font.pixelSize: 18
                font.weight: Font.DemiBold
                leftPadding: 24; topPadding: 20; bottomPadding: 6
            }

            function openFresh() {
                error = ""
                hostField.text = ""
                open()
                hostField.forceActiveFocus()
            }
            function submit() {
                error = backend.addHost(hostField.text)
                if (error === "") {
                    win.page = "overview"
                    close()
                }
            }

            // Sized by its content, not anchored, so the dialog grows to fit.
            ColumnLayout {
                width: parent.width
                spacing: 10
                TextField {
                    id: hostField
                    Layout.fillWidth: true
                    placeholderText: qsTr("SSH alias, hostname, or user@host")
                    onAccepted: addDialog.submit()
                }
                PlainText {
                    Layout.fillWidth: true
                    visible: addDialog.error !== ""
                    text: addDialog.error
                    color: S.bad; font.pixelSize: 12; wrapMode: Text.Wrap
                }
                PlainText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    color: S.dim; font.pixelSize: 12
                    text: qsTr("auspex connects with “ssh <host> python3”, so this machine needs key-based SSH to it and the host needs Python 3. Nothing is installed there.")
                }
                PlainText {
                    Layout.fillWidth: true
                    visible: !backend.saves
                    wrapMode: Text.Wrap
                    color: S.warn; font.pixelSize: 12
                    text: qsTr("Hosts were given on the command line, so this one is not saved.")
                }
            }

            // Add is an action, not Accept, so a refused name keeps the
            // dialog open with the reason shown.
            footer: DialogButtonBox {
                Material.background: "transparent"
                Button {
                    text: qsTr("Cancel")
                    flat: true
                    DialogButtonBox.buttonRole: DialogButtonBox.RejectRole
                }
                Button {
                    text: qsTr("Add")
                    highlighted: true
                    DialogButtonBox.buttonRole: DialogButtonBox.ActionRole
                    onClicked: addDialog.submit()
                }
            }
        }

        // ---------------------------------------------------- shortcuts
        Rectangle {
            anchors.fill: parent
            visible: win.helpVisible
            color: Qt.rgba(0, 0, 0, 0.6)
            TapHandler { onTapped: win.helpVisible = false }
            Rectangle {
                anchors.centerIn: parent
                width: 380
                height: helpColumn.implicitHeight + 40
                color: S.panelRaised
                border.color: S.border
                radius: theme.radius
                ColumnLayout {
                    id: helpColumn
                    anchors { fill: parent; margins: 20 }
                    spacing: 8
                    PlainText { text: qsTr("Keyboard shortcuts"); color: S.text; font.pixelSize: 16; font.weight: Font.DemiBold; Layout.bottomMargin: 6 }
                    Repeater {
                        model: [
                            ["O C G H", qsTr("Overview, CPU, GPU or History page")],
                            ["[  ]", qsTr("History: shorter or longer range")],
                            ["Backspace", qsTr("History: zoom out (drag a graph to zoom in)")],
                            ["←  →", qsTr("History: move the zoomed span")],
                            ["E", qsTr("History: export the span as CSV")],
                            ["Tab", qsTr("Next page")],
                            ["Esc", qsTr("Back to the overview")],
                            ["Ctrl 1–9", qsTr("Show host 1 to 9")],
                            ["Ctrl N", qsTr("Add a host")],
                            ["J / K", qsTr("Next / previous host")],
                            ["Space", qsTr("Pause or resume the numbers")],
                            ["S", qsTr("Change the process sort")],
                            ["R", qsTr("Reconnect now")],
                            ["?", qsTr("Show or hide shortcuts")],
                            ["Q", qsTr("Quit")]
                        ]
                        delegate: RowLayout {
                            required property var modelData
                            spacing: 14
                            Rectangle {
                                Layout.preferredWidth: 78
                                Layout.preferredHeight: 24
                                radius: Math.min(4, theme.radius)
                                color: S.track
                                PlainText { anchors.centerIn: parent; text: modelData[0]; color: S.text; font.pixelSize: 12; font.family: "monospace" }
                            }
                            PlainText { text: modelData[1]; color: S.dim; font.pixelSize: 13 }
                        }
                    }
                }
            }
        }
    }
}

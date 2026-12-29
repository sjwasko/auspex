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
    color: theme.window

    Material.theme: theme.dark ? Material.Dark : Material.Light
    Material.accent: theme.accent
    // No Material.roundedScale: it arrived in Qt 6.5, Ubuntu 24.04 ships
    // 6.4, and it doesn't reach child controls anyway; panels and dialogs
    // draw their own corners from theme.radius.

    readonly property var host: backend.current
    readonly property var sample: host ? host.sample : ({})
    readonly property bool hasData: host && host.sample && host.sample.cpu !== undefined
    property bool helpVisible: false
    // Single keys belong to a text box while one has focus (the process filter).
    readonly property bool shortcutsFree: !addDialog.visible && !elevateDialog.visible && !alertsOverlay.visible && !(win.activeFocusItem instanceof TextInput)
    // Space and Esc belong to a button while Tab has put the focus ring on it.
    readonly property bool onButton: win.activeFocusItem !== null && win.activeFocusItem.visualFocus === true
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
        else if (startDialog === "alerts" || startDialog === "alerts-diagnose") {
            alertsOverlay.autoDiagnose = startDialog === "alerts-diagnose"
            Qt.callLater(function () { alertsOverlay.open(null) })
        }
    }

    Shortcut { sequence: "?"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: win.helpVisible = !win.helpVisible }
    Shortcut {
        sequence: "Esc"; context: Qt.ApplicationShortcut; enabled: !addDialog.visible && !elevateDialog.visible
        onActivated: {
            if (win.activeFocusItem instanceof TextInput || win.onButton && !alertsOverlay.visible) win.activeFocusItem.focus = false
            else if (alertsOverlay.visible) alertsOverlay.close()
            else if (win.helpVisible) win.helpVisible = false
            else win.page = "overview"
        }
    }
    Shortcut {
        sequence: "F"; context: Qt.ApplicationShortcut
        enabled: !addDialog.visible && !elevateDialog.visible && !(win.activeFocusItem instanceof TextInput)
        onActivated: alertsOverlay.visible ? alertsOverlay.close() : alertsOverlay.open(null)
    }
    Shortcut { sequence: "T"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: theme.cycleMode() }
    Shortcut { sequence: "O"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: win.page = "overview" }
    Shortcut { sequence: "C"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: win.page = "cpu" }
    Shortcut { sequence: "G"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: win.page = "gpu" }
    Shortcut { sequence: "H"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: win.page = "history" }
    // On the history page: range, zoom, pan and export.
    Shortcut { sequence: "["; context: Qt.ApplicationShortcut; enabled: win.page === "history" && win.shortcutsFree; onActivated: historyView.setRange(historyView.rangeIndex - 1) }
    Shortcut { sequence: "]"; context: Qt.ApplicationShortcut; enabled: win.page === "history" && win.shortcutsFree; onActivated: historyView.setRange(historyView.rangeIndex + 1) }
    Shortcut { sequence: "Backspace"; context: Qt.ApplicationShortcut; enabled: win.page === "history" && win.shortcutsFree; onActivated: historyView.zoomOut() }
    Shortcut { sequence: "Left"; context: Qt.ApplicationShortcut; enabled: win.page === "history" && win.shortcutsFree; onActivated: historyView.pan(-1) }
    Shortcut { sequence: "Right"; context: Qt.ApplicationShortcut; enabled: win.page === "history" && win.shortcutsFree; onActivated: historyView.pan(1) }
    Shortcut { sequence: "E"; context: Qt.ApplicationShortcut; enabled: win.page === "history" && win.shortcutsFree; onActivated: historyView.exportCsv() }
    Shortcut {
        sequence: "Ctrl+Tab"; context: Qt.ApplicationShortcut
        enabled: win.shortcutsFree
        onActivated: {
            var ids = win.pages.map(function (p) { return p.id })
            win.page = ids[(ids.indexOf(win.page) + 1) % ids.length]
        }
    }
    Shortcut { sequence: "Q"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: Qt.quit() }
    Shortcut { sequence: "Space"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree && !win.onButton; onActivated: if (win.host) win.host.paused = !win.host.paused }
    Shortcut { sequence: "R"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: if (win.host) win.host.reconnect() }
    Shortcut { sequence: "S"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: processes.cycleSort() }
    Shortcut { sequence: "J"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: backend.currentIndex = (backend.currentIndex + 1) % backend.hosts.length }
    Shortcut { sequence: "K"; context: Qt.ApplicationShortcut; enabled: win.shortcutsFree; onActivated: backend.currentIndex = (backend.currentIndex + backend.hosts.length - 1) % backend.hosts.length }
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
        if (!h) return theme.faint
        if (h.status === "live") return h.paused ? theme.warn : theme.good
        if (h.status === "error" || h.status === "stale") return theme.bad
        return theme.warn
    }
    function statusText(h) {
        if (!h) return ""
        if (h.status === "live") return h.paused ? qsTr("paused") : qsTr("live")
        if (h.status === "connecting") return qsTr("connecting")
        if (h.status === "stale") return qsTr("stale")
        if (h.status === "error") return qsTr("disconnected")
        return qsTr("idle")
    }
    function live(h) { return h && h.status === "live" && h.sample && h.sample.cpu !== undefined }
    // The hotter of the CPU and GPU, and the chip's (or board's) power.
    function hostTemp(h) {
        if (!live(h)) return null
        var c = h.sample.cpu.temp_c, g = h.sample.gpu ? h.sample.gpu.temp_c : null
        return F.missing(c) ? (F.missing(g) ? null : g) : F.missing(g) ? c : Math.max(c, g)
    }
    function hostWatts(h) {
        if (!live(h)) return null
        var g = h.sample.gpu || {}
        return !F.missing(g.power_w) ? g.power_w : !F.missing(g.socket_w) ? g.socket_w : null
    }
    function thermalThrottle(h) { return live(h) && S.anyThermal(h.sample.throttling) }
    // Hot enough to look at: thermal throttling, or 95 °C (the alert threshold).
    function hostHot(h) { return thermalThrottle(h) || hostTemp(h) >= 95 }
    // The header's one-word state of the host on screen, worst first.
    function health(h) {
        if (!h) return null
        if (!live(h)) return h.status === "connecting" ? null : { label: qsTr("OFFLINE"), tone: theme.bad }
        if (thermalThrottle(h)) return { label: qsTr("THERMAL THROTTLE"), tone: theme.bad }
        if (hostTemp(h) >= 95) return { label: qsTr("HIGH TEMP"), tone: theme.bad }
        if ((h.sample.throttling || []).length) return { label: qsTr("POWER CAP"), tone: theme.warn }
        return { label: qsTr("NOMINAL"), tone: theme.good }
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
            // Tab stays inside whatever covers the page.
            enabled: !alertsOverlay.visible && !win.helpVisible

            // ---------------------------------------------------- sidebar
            Rectangle {
                Layout.fillHeight: true
                Layout.preferredWidth: 232
                color: theme.sidebar
                Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: theme.border }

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
                        PlainText { text: "auspex"; color: theme.text; font.pixelSize: 20; font.weight: Font.Bold; font.letterSpacing: 1 }
                    }

                    PlainText { text: qsTr("Views"); color: theme.dim; font.pixelSize: 11; font.weight: Font.DemiBold; Layout.bottomMargin: 2 }
                    Repeater {
                        model: win.pages
                        delegate: Rectangle {
                            id: pageRow
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.preferredHeight: 32
                            radius: theme.radiusMd
                            color: win.page === modelData.id ? theme.selected : pageHover.hovered ? theme.hover : "transparent"
                            HoverHandler { id: pageHover; cursorShape: Qt.PointingHandCursor }
                            TapHandler { onTapped: win.page = pageRow.modelData.id }
                            Pressable {
                                label: pageRow.modelData.label
                                selected: win.page === pageRow.modelData.id
                                onActivated: win.page = pageRow.modelData.id
                            }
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
                                    color: win.page === pageRow.modelData.id ? theme.text : theme.dim
                                    font.pixelSize: 13
                                    font.weight: win.page === pageRow.modelData.id ? Font.DemiBold : Font.Normal
                                    Layout.fillWidth: true
                                }
                                PlainText { text: pageRow.modelData.key; color: theme.faint; font.pixelSize: 11; font.family: "monospace" }
                            }
                        }
                    }

                    PlainText { text: qsTr("Hosts"); color: theme.dim; font.pixelSize: 11; font.weight: Font.DemiBold; Layout.bottomMargin: 2; Layout.topMargin: 16 }
                    Repeater {
                        model: backend.hosts
                        delegate: Rectangle {
                            id: hostRow
                            required property var modelData
                            required property int index
                            readonly property bool current: backend.currentIndex === index
                            readonly property var temp: win.hostTemp(modelData)
                            readonly property var watts: win.hostWatts(modelData)
                            Layout.fillWidth: true
                            Layout.preferredHeight: 50
                            radius: theme.radiusMd
                            color: current ? theme.selected : hover.hovered ? theme.hover : "transparent"
                            // Red while thermally hot, whether or not it's on screen.
                            border.color: win.hostHot(modelData) ? theme.bad : current ? theme.accent : "transparent"
                            HoverHandler { id: hover; cursorShape: Qt.PointingHandCursor }
                            TapHandler { onTapped: backend.currentIndex = hostRow.index }
                            // Right-click: watch this host as root, or stop.
                            TapHandler {
                                acceptedButtons: Qt.RightButton
                                onTapped: { hostMenu.openFor(hostRow.modelData, hostRow.index); hostMenu.popup() }
                            }
                            Pressable {
                                label: hostRow.modelData.name + ", " + win.statusText(hostRow.modelData)
                                selected: hostRow.current
                                onActivated: backend.currentIndex = hostRow.index
                                // The Menu key, or Shift+F10, is the keyboard's right-click.
                                Keys.onPressed: function (event) {
                                    if (event.key !== Qt.Key_Menu && !(event.key === Qt.Key_F10 && event.modifiers & Qt.ShiftModifier)) return
                                    event.accepted = true
                                    hostMenu.openFor(hostRow.modelData, hostRow.index)
                                    var at = hostRow.mapToItem(page, 12, hostRow.height)
                                    hostMenu.popup(page, at.x, at.y)
                                }
                            }
                            RowLayout {
                                anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                spacing: 9
                                Rectangle { width: 8; height: 8; radius: 4; color: win.statusColor(hostRow.modelData) }
                                ColumnLayout {
                                    spacing: 3
                                    Layout.fillWidth: true
                                    RowLayout {
                                        spacing: 5
                                        Layout.fillWidth: true
                                        PlainText { text: hostRow.modelData.name; color: theme.text; font.pixelSize: 13; font.weight: Font.DemiBold; elide: Text.ElideRight; Layout.fillWidth: true }
                                        Badge {
                                            visible: hostRow.modelData.elevated
                                            implicitHeight: 17; fontSize: 10
                                            text: qsTr("root"); tone: theme.warn
                                        }
                                        Badge {
                                            visible: hostRow.temp !== null
                                            implicitHeight: 17; fontSize: 10; strong: true
                                            text: F.temp(hostRow.temp)
                                            tone: hostRow.temp >= 60 ? S.heat(hostRow.temp, theme) : "transparent"
                                        }
                                        PlainText {
                                            visible: !hover.hovered || backend.hosts.length < 2
                                            text: hostRow.index < 9 ? qsTr("Ctrl %1").arg(hostRow.index + 1) : ""
                                            color: theme.faint; font.pixelSize: 10
                                        }
                                        PlainText {
                                            visible: hover.hovered && backend.hosts.length > 1
                                            text: "×"
                                            color: removeHover.hovered ? theme.bad : theme.dim
                                            font.pixelSize: 16
                                            Layout.preferredHeight: 17
                                            verticalAlignment: Text.AlignVCenter
                                            HoverHandler { id: removeHover; cursorShape: Qt.PointingHandCursor }
                                            TapHandler { onTapped: backend.removeHost(hostRow.index) }
                                            UiToolTip { visible: removeHover.hovered; text: qsTr("Remove from dashboard") }
                                        }
                                    }
                                    PlainText {
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                        text: !win.live(hostRow.modelData) ? win.statusText(hostRow.modelData)
                                              : [qsTr("CPU %1").arg(F.pct(hostRow.modelData.sample.cpu.util)),
                                                 qsTr("GPU %1").arg(F.pct(hostRow.modelData.sample.gpu ? hostRow.modelData.sample.gpu.busy : null)),
                                                 hostRow.watts === null ? "" : F.watts(hostRow.watts)].filter(function (t) { return t }).join(" · ")
                                        color: win.hostHot(hostRow.modelData) ? theme.bad : theme.dim
                                        font.pixelSize: 11
                                    }
                                }
                            }
                        }
                    }

                    UiButton {
                        Layout.fillWidth: true
                        Layout.topMargin: 2
                        implicitHeight: 32
                        text: qsTr("+ Add host")
                        tip: qsTr("Add a host (Ctrl+N)")
                        onClicked: addDialog.openFresh()
                    }

                    // Alerts are things worth looking up from a render for:
                    // what's happening now pinned on top, then what happened
                    // this session, newest first. F opens them all.
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: 18
                        spacing: 6
                        PlainText { text: qsTr("Alerts"); color: theme.dim; font.pixelSize: 11; font.weight: Font.DemiBold }
                        Badge {
                            visible: sideAlerts.active > 0
                            implicitHeight: 18; fontSize: 10; strong: true
                            tone: theme.warn
                            text: sideAlerts.active
                        }
                        Item { Layout.fillWidth: true }
                        UiButton {
                            variant: "ghost"
                            implicitHeight: 22; fontSize: 11
                            leftPadding: 8; rightPadding: 8
                            text: qsTr("Expand")
                            tip: qsTr("Every alert, and Diagnose with AI (F)")
                            onClicked: alertsOverlay.open(null)
                        }
                    }
                    ListView {
                        id: sideAlerts
                        readonly property int active: model.filter(function (e) { return e.active }).length
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumHeight: 48
                        clip: true
                        spacing: 6
                        model: win.host ? backend.episodes.filter(function (e) { return e.host === win.host.name }) : []
                        delegate: AlertCard {
                            required property var modelData
                            width: ListView.view.width
                            compact: true
                            episode: modelData
                            now: win.now
                            onClicked: alertsOverlay.open(modelData)
                        }
                        PlainText {
                            visible: sideAlerts.count === 0
                            anchors { left: parent.left; top: parent.top; topMargin: 4 }
                            text: qsTr("All quiet")
                            color: theme.faint; font.pixelSize: 12
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        PlainText { text: qsTr("? for shortcuts"); color: theme.faint; font.pixelSize: 11 }
                        Item { Layout.fillWidth: true }
                        // Set from the PKGBUILD's pkgver in main.cpp.
                        PlainText { text: "v" + Qt.application.version; color: theme.faint; font.pixelSize: 11 }
                    }
                }
            }

            // ---------------------------------------------------- overview
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 0

                // Header: what's on screen, the host's state at a glance, and
                // the controls that must never scroll away. Fixed height, so
                // a short window squeezes the page under it, not the header;
                // the less important chips drop out first as it narrows.
                RowLayout {
                    id: header
                    readonly property var health: win.health(win.host)
                    readonly property var cpuTemp: win.hasData ? (win.sample.cpu || {}).temp_c : null
                    readonly property var gpuTemp: win.hasData ? (win.sample.gpu || {}).temp_c : null
                    readonly property var watts: win.hostWatts(win.host)
                    Layout.fillWidth: true
                    Layout.preferredHeight: 68
                    Layout.minimumHeight: 68
                    Layout.leftMargin: 20
                    Layout.rightMargin: 20
                    spacing: 8
                    ColumnLayout {
                        spacing: 1
                        Layout.fillWidth: true
                        Layout.minimumWidth: 120
                        PlainText { text: win.page === "cpu" ? qsTr("CPU") : win.page === "gpu" ? qsTr("GPU") : win.page === "history" ? qsTr("History") : qsTr("Overview"); color: theme.text; font.pixelSize: 22; font.weight: Font.DemiBold }
                        PlainText {
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                            text: win.host && win.host.hello.cpu_model
                                  ? [win.host.hello.host, win.host.hello.cpu_model, win.host.hello.npu ? qsTr("NPU") : ""].filter(function (s) { return s }).join("  ·  ")
                                  : (win.host ? win.host.name : "")
                            color: theme.dim; font.pixelSize: 12
                        }
                    }
                    Badge {
                        visible: header.health !== null
                        dot: true; strong: true; fontSize: 11
                        text: header.health ? header.health.label : ""
                        tone: header.health ? header.health.tone : "transparent"
                        tip: win.hasData && (win.sample.throttling || []).length ? qsTr("Throttling: %1").arg(win.sample.throttling.join(", ")) : ""
                    }
                    Badge {
                        visible: !F.missing(header.cpuTemp) && header.width > 640
                        fontSize: 11; strong: true
                        text: qsTr("CPU %1").arg(F.temp(header.cpuTemp))
                        tone: header.cpuTemp >= 60 ? S.heat(header.cpuTemp, theme) : "transparent"
                    }
                    Badge {
                        visible: !F.missing(header.gpuTemp) && header.width > 640
                        fontSize: 11; strong: true
                        text: qsTr("GPU %1").arg(F.temp(header.gpuTemp))
                        tone: header.gpuTemp >= 60 ? S.heat(header.gpuTemp, theme) : "transparent"
                    }
                    Badge {
                        visible: header.watts !== null && header.width > 700
                        fontSize: 11; strong: true
                        text: F.watts(header.watts)
                    }
                    PlainText {
                        visible: win.hasData && header.width > 860
                        text: qsTr("up %1").arg(F.duration(win.sample.uptime))
                        color: theme.dim; font.pixelSize: 12
                    }
                    UiButton {
                        visible: win.live(win.host)
                        text: win.host && win.host.paused ? qsTr("Resume") : qsTr("Pause")
                        tone: win.host && win.host.paused ? theme.warn : "transparent"
                        tip: qsTr("Hold the numbers still (Space)")
                        onClicked: win.host.paused = !win.host.paused
                    }
                    Badge {
                        dot: true
                        dotColor: win.statusColor(win.host)
                        text: win.statusText(win.host)
                    }
                    ThemeButton {}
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
                        Layout.preferredHeight: memoryPanel.implicitHeight
                        Layout.maximumHeight: memoryPanel.implicitHeight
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
                    onEpisodeClicked: function (e) { alertsOverlay.open(e) }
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
                            color: theme.text; font.pixelSize: 18; font.weight: Font.DemiBold
                        }
                        PlainText {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            visible: win.host && win.host.error !== ""
                            text: win.host ? win.host.error : ""
                            color: theme.bad; font.pixelSize: 13; font.family: "monospace"
                        }
                        PlainText {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            visible: win.host && win.host.status === "error"
                            text: qsTr("auspex runs its agent with “ssh %1 python3”, so this machine needs key-based SSH access and the other one needs Python 3. Retrying on its own; press R to retry now.").arg(win.host ? win.host.name : "")
                            color: theme.dim; font.pixelSize: 12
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
                        color: theme.faint; font.pixelSize: 11
                    }
                    Item { Layout.fillWidth: true }
                    PlainText {
                        text: win.host && win.host.paused ? qsTr("Paused · Space resumes") : qsTr("Space pauses")
                        color: win.host && win.host.paused ? theme.warn : theme.faint
                        font.pixelSize: 11
                    }
                }
            }
        }

        // Every alert, full window, with Diagnose with AI.
        AlertsOverlay {
            id: alertsOverlay
            anchors.fill: parent
        }

        // ---------------------------------------------------- add host
        Menu {
            id: hostMenu
            property var target: null
            property int targetIndex: -1
            function openFor(host, index) { target = host; targetIndex = index }
            padding: 4
            background: Rectangle { implicitWidth: 208; color: theme.panel; border.color: theme.border; radius: theme.radiusMd }
            UiMenuItem {
                text: hostMenu.target && hostMenu.target.elevated ? qsTr("Stop watching as root") : qsTr("Watch as root…")
                onTriggered: {
                    if (hostMenu.target.elevated) hostMenu.target.dropElevation()
                    else elevateDialog.openFor(hostMenu.target)
                }
            }
            UiMenuItem {
                text: qsTr("Reconnect")
                onTriggered: hostMenu.target.reconnect()
            }
            UiMenuItem {
                text: qsTr("Remove from dashboard")
                destructive: true
                enabled: backend.hosts.length > 1
                // The list may have changed while the menu was open.
                onTriggered: if (backend.hosts[hostMenu.targetIndex] === hostMenu.target) backend.removeHost(hostMenu.targetIndex)
            }
        }

        // The sudo password for one host. It goes to sudo over the same ssh
        // connection and is kept in memory for this session only.
        UiDialog {
            id: elevateDialog
            property var target: null
            width: 480
            title: target ? qsTr("Watch %1 as root").arg(target.name) : ""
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
                UiInput {
                    id: passwordField
                    invalid: !!elevateDialog.target && elevateDialog.target.elevationError !== ""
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
                    color: theme.dim; font.pixelSize: 12
                }
                PlainText {
                    Layout.fillWidth: true
                    visible: elevateDialog.target && !elevateDialog.target.elevating && elevateDialog.target.elevationError !== ""
                    text: elevateDialog.target ? elevateDialog.target.elevationError : ""
                    color: theme.bad; font.pixelSize: 12; wrapMode: Text.Wrap
                }
                PlainText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    color: theme.dim; font.pixelSize: 12
                    text: qsTr("The agent runs through sudo, which opens what only root can read: power and clocks on a Mac (powermetrics), Intel's RAPL power, and every user's GPU use. The password goes to sudo over this host's ssh connection, is kept in memory until you quit or stop, and is never saved. A wrong password counts as one failed sudo attempt.")
                }
            }
            footer: DialogButtons {
                action: qsTr("Watch as root")
                ready: passwordField.text !== "" && !(elevateDialog.target && elevateDialog.target.elevating)
                onCancelled: elevateDialog.close()
                onConfirmed: elevateDialog.submit()
            }
        }

        UiDialog {
            id: addDialog
            width: 460
            title: qsTr("Add a host")
            property string error: ""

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
                UiInput {
                    id: hostField
                    invalid: addDialog.error !== ""
                    onTextChanged: addDialog.error = ""
                    Layout.fillWidth: true
                    placeholderText: qsTr("SSH alias, hostname, or user@host")
                    onAccepted: addDialog.submit()
                }
                PlainText {
                    Layout.fillWidth: true
                    visible: addDialog.error !== ""
                    text: addDialog.error
                    color: theme.bad; font.pixelSize: 12; wrapMode: Text.Wrap
                }
                PlainText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    color: theme.dim; font.pixelSize: 12
                    text: qsTr("auspex connects with “ssh <host> python3”, so this machine needs key-based SSH to it and the host needs Python 3. Nothing is installed there.")
                }
                PlainText {
                    Layout.fillWidth: true
                    visible: !backend.saves
                    wrapMode: Text.Wrap
                    color: theme.warn; font.pixelSize: 12
                    text: qsTr("Hosts were given on the command line, so this one is not saved.")
                }
            }

            // Add is an action, not Accept, so a refused name keeps the
            // dialog open with the reason shown.
            footer: DialogButtons {
                action: qsTr("Add")
                ready: hostField.text.trim() !== ""
                onCancelled: addDialog.close()
                onConfirmed: addDialog.submit()
            }
        }

        // ---------------------------------------------------- shortcuts
        Rectangle {
            anchors.fill: parent
            visible: win.helpVisible
            color: Qt.rgba(0, 0, 0, 0.5)
            TapHandler { onTapped: win.helpVisible = false }
            Rectangle {
                anchors.centerIn: parent
                width: 420
                height: helpColumn.implicitHeight + 40
                color: theme.panel
                border.color: theme.border
                radius: theme.radius
                ColumnLayout {
                    id: helpColumn
                    anchors { fill: parent; margins: 20 }
                    spacing: 8
                    PlainText { text: qsTr("Keyboard shortcuts"); color: theme.text; font.pixelSize: 16; font.weight: Font.DemiBold; Layout.bottomMargin: 6 }
                    Repeater {
                        model: [
                            ["O C G H", qsTr("Overview, CPU, GPU or History page")],
                            ["[  ]", qsTr("History: shorter or longer range")],
                            ["Backspace", qsTr("History: zoom out (drag a graph to zoom in)")],
                            ["←  →", qsTr("History: move the zoomed span")],
                            ["E", qsTr("History: export the span as CSV")],
                            ["Ctrl Tab", qsTr("Next page")],
                            ["Tab", qsTr("Move to the next button; Space or Enter presses it")],
                            ["F", qsTr("Alerts and Diagnose with AI")],
                            ["Esc", qsTr("Close alerts, back to the overview, or leave a button or the filter")],
                            ["Ctrl 1–9", qsTr("Show host 1 to 9")],
                            ["Ctrl N", qsTr("Add a host")],
                            ["J / K", qsTr("Next / previous host")],
                            ["Space", qsTr("Pause or resume the numbers")],
                            ["S", qsTr("Change the process sort")],
                            ["T", qsTr("Theme: system, light or dark")],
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
                                radius: theme.radiusSm
                                color: theme.track
                                PlainText { anchors.centerIn: parent; text: modelData[0]; color: theme.text; font.pixelSize: 12; font.family: "monospace" }
                            }
                            PlainText { text: modelData[1]; color: theme.dim; font.pixelSize: 13 }
                        }
                    }
                    PlainText {
                        Layout.topMargin: 6
                        text: qsTr("Single keys wait while you type in the process filter.")
                        color: theme.faint; font.pixelSize: 12
                    }
                }
            }
        }
    }
}

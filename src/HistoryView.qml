import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "Style.js" as S
import "Format.js" as F
import "Episode.js" as E

// Up to a year of one GPU's history. Pick a GPU and a range; drag across any
// graph to zoom into that span (finer tables take over as it narrows), and
// Backspace or a double-click zooms back out.
Flickable {
    id: root
    property var host                       // the host on screen, to pick its GPU first
    property int gpuId: -1
    property var gpuList: []
    readonly property var ranges: [
        { label: qsTr("1 h"), seconds: 3600 }, { label: qsTr("6 h"), seconds: 21600 },
        { label: qsTr("24 h"), seconds: 86400 }, { label: qsTr("7 d"), seconds: 604800 },
        { label: qsTr("30 d"), seconds: 2592000 }, { label: qsTr("365 d"), seconds: 31536000 }
    ]
    property int rangeIndex: startRange >= 0 && startRange < 6 ? startRange : 0
    // Zoom levels as [from, to] in seconds; empty means the live range.
    property var zooms: []
    readonly property bool zoomed: zooms.length > 0
    property real from: 0
    property real to: 0
    property var result: ({})
    property var summary: ({})
    property var episodes: []                // alert episodes in the span, for the lane
    signal episodeClicked(var episode)
    property int hoverIndex: -1
    property string notice

    readonly property var series: result.series || ({})
    readonly property int count: result.count || 0
    readonly property real step: result.step || 1
    readonly property var gpuInfo: {
        for (var i = 0; i < gpuList.length; i++) if (gpuList[i].id === gpuId) return gpuList[i]
        return null
    }
    readonly property bool hasTokens: (summary.tok_read || 0) + (summary.tok_write || 0) > 0
    readonly property real hoverTime: hoverIndex >= 0 ? (result.from || 0) + hoverIndex * step : 0

    function maxOf(list, floor) {
        var m = floor
        for (var i = 0; i < (list || []).length; i++) if (!isNaN(list[i]) && list[i] > m) m = list[i]
        return m
    }
    function pickGpu() {
        gpuList = history.gpus()
        if (gpuInfo) return
        var preferred = host ? history.gpuFor(host.name) : -1
        gpuId = preferred >= 0 ? preferred : (gpuList.length ? gpuList[0].id : -1)
    }
    function reload() {
        if (gpuId < 0) { result = ({}); summary = ({}); return }
        if (!zoomed) {
            to = Date.now() / 1000
            from = to - ranges[rangeIndex].seconds
        }
        result = history.query(gpuId, from, to, Math.max(60, Math.min(900, Math.round(width / 2))))
        summary = history.summary(gpuId, from, to)
        var name = gpuInfo ? gpuInfo.host : ""
        var live = backend.episodes.filter(function (e) {
            return e.host === name && e.start / 1000 < to && (e.active || e.end / 1000 > from)
        })
        episodes = name ? E.merge(live, history.episodes(name, from, to)) : []
    }
    // "Thermal (CPU) 6m 31s · Power (fast) 6m 09s", the top three.
    function reasonsText(list) {
        return (list || []).slice(0, 3).map(function (r) { return r.reason + " " + F.duration(r.seconds) }).join("  ·  ")
    }
    function zoomTo(a, b) {
        if (b <= a) return
        var start = (result.from || from) + a * step, end = (result.from || from) + (b + 1) * step
        if (end - start < 60) { var mid = (start + end) / 2; start = mid - 30; end = mid + 30 }
        zooms = zooms.concat([[from, to]])
        from = start; to = end
        reload()
    }
    function zoomOut() {
        if (!zoomed) { if (rangeIndex < ranges.length - 1) { rangeIndex++; reload() } return }
        var last = zooms[zooms.length - 1]
        zooms = zooms.slice(0, zooms.length - 1)
        from = last[0]; to = last[1]
        reload()
    }
    function setRange(i) { rangeIndex = Math.max(0, Math.min(ranges.length - 1, i)); zooms = []; reload() }
    // Moves a zoomed view by half its width, never past now.
    function pan(direction) {
        var span = to - from
        var shift = direction * span / 2
        var now = Date.now() / 1000
        if (to + shift > now) shift = now - to
        if (!zoomed) zooms = [[from, to]]
        from += shift; to += shift
        reload()
    }
    function exportCsv() {
        if (gpuId < 0) return
        var file = history.exportPath(gpuId, from, to)
        var error = history.exportCsv(gpuId, from, to, file)
        notice = error !== "" ? error : qsTr("Saved %1").arg(file)
    }
    function timeText(t, span) {
        var d = new Date(t * 1000)
        if (span <= 86400) return Qt.formatDateTime(d, "h:mm AP")
        if (span <= 30 * 86400) return Qt.formatDateTime(d, "MMM d, h:mm AP")
        return Qt.formatDate(d, "MMM d")
    }
    function energyText(j) {
        if (F.missing(j)) return "—"
        var wh = j / 3600
        return wh >= 1000 ? qsTr("%1 kWh").arg(F.num(wh / 1000, 2)) : qsTr("%1 Wh").arg(F.num(wh, wh < 10 ? 1 : 0))
    }
    function tierText(tier) {
        return tier === "s1" ? qsTr("every second") : tier === "m1" ? qsTr("per-minute averages") : qsTr("10-minute averages")
    }

    onGpuIdChanged: { zooms = []; reload() }
    onVisibleChanged: if (visible) { pickGpu(); reload() }
    Component.onCompleted: { pickGpu(); reload() }
    // The live range follows the clock; a zoomed view holds still.
    Timer {
        // About as often as a new point can appear: rereading a day takes a while.
        interval: Math.max(5000, Math.min(60000, root.step * 1000))
        running: root.visible
        repeat: true
        // A zoomed view holds still; the GPU list refreshes either way.
        onTriggered: { root.pickGpu(); if (!root.zoomed) root.reload() }
    }

    clip: true
    contentWidth: width
    contentHeight: column.implicitHeight + 20
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    ColumnLayout {
        id: column
        x: 20
        width: root.width - 40
        spacing: 12

        // GPU picker and range.
        Flow {
            Layout.fillWidth: true
            spacing: 8
            Repeater {
                model: root.gpuList
                delegate: UiButton {
                    required property var modelData
                    implicitHeight: 30
                    selectable: true
                    selected: modelData.id === root.gpuId
                    text: qsTr("%1 · %2").arg(modelData.host).arg(modelData.name || modelData.vendor)
                    onClicked: root.gpuId = modelData.id
                }
            }
            Item { width: 16; height: 30 }
            Segmented {
                model: root.ranges.map(function (r, i) { return { id: i, label: r.label } })
                current: root.zoomed ? -1 : root.rangeIndex
                onPicked: function (id) { root.setRange(id) }
            }
            Item { width: 16; height: 30 }
            UiButton {
                visible: root.gpuId >= 0
                implicitHeight: 30
                text: qsTr("Export CSV")
                tip: qsTr("Save this span as CSV (E)")
                onClicked: root.exportCsv()
            }
        }

        // Where we are, and how to get back.
        RowLayout {
            Layout.fillWidth: true
            visible: root.gpuId >= 0
            spacing: 12
            PlainText {
                text: qsTr("%1 – %2").arg(Qt.formatDateTime(new Date(root.from * 1000), "MMM d, h:mm AP"))
                                     .arg(Qt.formatDateTime(new Date(root.to * 1000), "MMM d, h:mm AP"))
                color: theme.text; font.pixelSize: 13; font.weight: Font.DemiBold
            }
            PlainText { text: root.tierText(root.result.tier); color: theme.dim; font.pixelSize: 12 }
            PlainText {
                visible: root.hoverIndex >= 0
                text: visible ? qsTr("at %1%2").arg(Qt.formatDateTime(new Date(root.hoverTime * 1000), root.to - root.from <= 86400 ? "h:mm:ss AP" : "MMM d, h:mm AP"))
                                 .arg(root.result.top && root.result.top[root.hoverIndex] ? qsTr(" · %1 on the GPU").arg(root.result.top[root.hoverIndex]) : "") : ""
                color: theme.accentText; font.pixelSize: 12
            }
            Item { Layout.fillWidth: true }
            PlainText {
                text: root.zoomed ? qsTr("Zoomed in · Backspace to zoom out · ← → to move") : qsTr("Drag across a graph to zoom in · [ ] to change the range")
                color: theme.faint; font.pixelSize: 11
            }
        }
        PlainText {
            visible: root.notice !== ""
            text: root.notice
            color: theme.dim; font.pixelSize: 12
            Layout.fillWidth: true
            elide: Text.ElideMiddle
        }

        // Totals for the span on screen.
        Rectangle {
            visible: root.gpuId >= 0
            Layout.fillWidth: true
            Layout.preferredHeight: Math.max(70, summaryFlow.implicitHeight + 28)
            color: theme.panel
            border.color: theme.border
            radius: theme.radius
            Flow {
                id: summaryFlow
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 14 }
                spacing: 34
                Stat { label: qsTr("Recorded"); value: F.duration(root.summary.seconds) }
                Stat { label: qsTr("Average busy"); value: F.pct(root.summary.busy_avg); color: theme.gpu }
                Stat { label: qsTr("Peak busy"); value: F.pct(root.summary.busy_max) }
                Stat { label: qsTr("Average power"); value: F.watts(root.summary.power_avg) }
                Stat { label: qsTr("Peak power"); value: F.watts(root.summary.power_max) }
                Stat { label: qsTr("Energy"); value: root.energyText(root.summary.energy_j) }
                Stat { label: qsTr("Peak temperature"); value: F.temp(root.summary.temp_max) }
                Stat {
                    label: qsTr("Throttled")
                    value: F.missing(root.summary.throttled_s) ? "—" : F.duration(root.summary.throttled_s)
                    color: root.summary.throttled_s > 0 ? theme.warn : theme.text
                }
                Stat {
                    visible: (root.summary.throttled_by_reason || []).length > 0
                    label: qsTr("Why it throttled")
                    value: root.reasonsText(root.summary.throttled_by_reason)
                    color: root.summary.thermal_seconds > 0 ? theme.bad : theme.warn
                }
                Stat { visible: root.hasTokens; label: qsTr("Tokens read"); value: F.tokens(root.summary.tok_read); color: theme.cpu }
                Stat { visible: root.hasTokens; label: qsTr("Read speed"); value: qsTr("%1 tok/s").arg(F.tps(root.summary.read_tps)) }
                Stat { visible: root.hasTokens; label: qsTr("Tokens written"); value: F.tokens(root.summary.tok_write); color: theme.gpu }
                Stat { visible: root.hasTokens; label: qsTr("Write speed"); value: qsTr("%1 tok/s").arg(F.tps(root.summary.write_tps)) }
                Stat { label: qsTr("Average bandwidth"); value: F.pct(root.summary.bandwidth_avg) }
                Stat { label: qsTr("Peak GPU memory"); value: F.missing(root.summary.mem_max) ? "—" : qsTr("%1 GiB").arg(F.num(root.summary.mem_max, 1)) }
            }
        }

        // Alert episodes along the span: where they start and how long they
        // last, coloured by severity. Click one to open it in Alerts.
        Rectangle {
            visible: root.gpuId >= 0
            Layout.fillWidth: true
            Layout.preferredHeight: 58
            color: theme.panel
            border.color: theme.border
            radius: theme.radius
            PlainText {
                x: 14; y: 9
                text: root.episodes.length ? qsTr("Alerts  ·  %1").arg(root.episodes.length) : qsTr("Alerts  ·  none in this span")
                color: theme.dim; font.pixelSize: 11; font.weight: Font.DemiBold
            }
            // One picture, not an item per alert: a day can hold a thousand.
            Canvas {
                id: lane
                property var hovered: null
                readonly property color line: theme.border
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom; leftMargin: 14; rightMargin: 14; bottomMargin: 10 }
                height: 18
                function bar(e) {
                    var span = Math.max(1, root.to - root.from)
                    var a = Math.max(root.from, e.start / 1000), b = Math.min(root.to, e.active || !e.end ? root.to : e.end / 1000)
                    return { x: (a - root.from) / span * width, width: Math.max(4, (b - a) / span * width),
                             height: e.severity === "critical" ? 18 : e.severity === "warn" ? 14 : 10 }
                }
                // The alert drawn on top at x.
                function at(x) {
                    for (var i = root.episodes.length - 1; i >= 0; i--) {
                        var r = bar(root.episodes[i])
                        if (x >= r.x && x <= r.x + r.width) return root.episodes[i]
                    }
                    return null
                }
                onPaint: {
                    var c = getContext("2d")
                    c.clearRect(0, 0, width, height)
                    c.globalAlpha = 1
                    c.fillStyle = line
                    c.fillRect(0, height / 2, width, 1)
                    c.globalAlpha = 0.75
                    for (var i = 0; i < root.episodes.length; i++) {
                        var e = root.episodes[i], r = bar(e)
                        c.fillStyle = E.tone(e, theme)
                        c.fillRect(r.x, (height - r.height) / 2, r.width, r.height)
                    }
                }
                onLineChanged: requestPaint()
                onWidthChanged: requestPaint()
                Connections { target: root; function onEpisodesChanged() { lane.requestPaint() } }
                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: lane.hovered ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onPositionChanged: function (mouse) { lane.hovered = lane.at(mouse.x) }
                    onExited: lane.hovered = null
                    onClicked: function (mouse) { var e = lane.at(mouse.x); if (e) root.episodeClicked(e) }
                }
                Rectangle {
                    readonly property var r: lane.hovered ? lane.bar(lane.hovered) : ({ x: 0, width: 0, height: 0 })
                    visible: lane.hovered !== null
                    x: r.x; width: r.width; height: r.height
                    anchors.verticalCenter: parent.verticalCenter
                    radius: 2
                    color: E.tone(lane.hovered, theme)
                    UiToolTip {
                        visible: lane.hovered !== null
                        delay: 200
                        text: lane.hovered ? E.title(lane.hovered) + "\n" + F.when(lane.hovered.start) + " · " + E.span(lane.hovered, Date.now()) : ""
                    }
                }
            }
        }

        GridLayout {
            visible: root.gpuId >= 0
            Layout.fillWidth: true
            columns: 2
            columnSpacing: 12
            rowSpacing: 12

            HistoryGraph {
                visible: root.hasTokens
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Tokens read")
                note: qsTr("tokens per second while a model worked")
                values: root.series.read_tps || []
                maximum: root.maxOf(root.series.read_tps, 10) * 1.15
                color: theme.cpu
                format: function (v) { return F.missing(v) ? "—" : qsTr("%1 tok/s").arg(F.tps(v)) }
            }
            HistoryGraph {
                visible: root.hasTokens
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Tokens written")
                note: qsTr("tokens per second while a model worked")
                values: root.series.write_tps || []
                maximum: root.maxOf(root.series.write_tps, 10) * 1.15
                color: theme.gpu
                format: function (v) { return F.missing(v) ? "—" : qsTr("%1 tok/s").arg(F.tps(v)) }
            }
            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Busy")
                note: qsTr("average, with the peak as the line")
                values: root.series.busy || []
                values2: root.series.busy_max || []
                line2Label: qsTr("peak")
                color: theme.gpu
                format: function (v) { return F.pct(v) }
            }
            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Power")
                note: qsTr("with the peak as the line")
                values: root.series.power || []
                values2: root.series.power_max || []
                line2Label: qsTr("peak")
                maximum: root.maxOf(root.series.power_max, 10) * 1.15
                color: theme.text
                color2: theme.gpu
                format: function (v) { return F.watts(v) }
            }
            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Temperature")
                note: qsTr("with the peak as the line")
                values: root.series.temp || []
                values2: root.series.temp_max || []
                line2Label: qsTr("peak")
                maximum: 105
                color: theme.temperature
                color2: theme.bad
                format: function (v) { return F.temp(v) }
            }
            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Memory bandwidth")
                note: root.gpuInfo && root.gpuInfo.vendor === "nvidia" ? qsTr("memory controller load") : qsTr("share of peak, with the peak as the line")
                values: root.series.bandwidth || []
                values2: root.series.bandwidth_max || []
                line2Label: qsTr("peak")
                color: theme.cpu
                color2: theme.warn
                format: function (v) { return F.pct(v) }
            }
            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Shader clock")
                values: root.series.mhz || []
                maximum: root.maxOf(root.series.mhz, 500) * 1.1
                color: theme.gpu
                format: function (v) { return F.mhz(v) }
            }
            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("GPU memory")
                values: root.series.mem_gib || []
                maximum: root.maxOf(root.series.mem_gib, 1) * 1.2
                color: theme.vram
                format: function (v) { return F.missing(v) ? "—" : qsTr("%1 GiB").arg(F.num(v, 1)) }
            }
            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Video")
                note: qsTr("media engines, with decode as the line")
                values: root.series.media || []
                values2: root.series.dec || []
                line2Label: qsTr("decode")
                color: theme.vram
                format: function (v) { return F.pct(v) }
            }
            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Throttled")
                note: qsTr("share of time, with NVIDIA's clock held back as the line")
                values: (root.series.throttled || []).map(function (v) { return v * 100 })
                values2: root.series.held || []
                line2Label: qsTr("held back")
                color: theme.warn
                color2: theme.bad
                format: function (v) { return F.pct(v) }
            }
        }

        // Time across the bottom of the graphs.
        RowLayout {
            visible: root.gpuId >= 0
            Layout.fillWidth: true
            Repeater {
                model: 5
                delegate: PlainText {
                    required property int index
                    Layout.fillWidth: true
                    horizontalAlignment: index === 0 ? Text.AlignLeft : index === 4 ? Text.AlignRight : Text.AlignHCenter
                    text: root.timeText(root.from + (root.to - root.from) * index / 4, root.to - root.from)
                    color: theme.faint; font.pixelSize: 11
                }
            }
        }

        Panel {
            visible: root.gpuId >= 0
            Layout.fillWidth: true
            Layout.preferredHeight: 60 + Math.max(1, (root.summary.top || []).length) * 24
            title: qsTr("What was running")
            note: qsTr("the process doing the most GPU work, by time")
            ColumnLayout {
                anchors.fill: parent
                spacing: 4
                PlainText {
                    visible: !(root.summary.top || []).length
                    text: qsTr("No GPU process was recorded in this span.")
                    color: theme.dim; font.pixelSize: 12
                }
                Repeater {
                    model: root.summary.top || []
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        spacing: 10
                        PlainText { text: modelData.name; color: theme.text; font.pixelSize: 12; Layout.preferredWidth: 200; elide: Text.ElideRight }
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 6
                            radius: Math.min(3, theme.radius)
                            color: theme.track
                            Rectangle {
                                width: parent.width * Math.min(1, modelData.seconds / Math.max(1, root.summary.seconds || 1))
                                height: parent.height; radius: Math.min(3, theme.radius); color: theme.gpu
                            }
                        }
                        PlainText { text: F.duration(modelData.seconds); color: theme.dim; font.pixelSize: 12; Layout.preferredWidth: 80; horizontalAlignment: Text.AlignRight }
                    }
                }
            }
        }

        // Nothing recorded yet.
        ColumnLayout {
            visible: root.gpuId < 0
            Layout.fillWidth: true
            Layout.topMargin: 80
            spacing: 10
            PlainText {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: qsTr("No history yet")
                color: theme.text; font.pixelSize: 18; font.weight: Font.DemiBold
            }
            PlainText {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                text: qsTr("auspex records every GPU it watches, once a second, and keeps a year. To keep recording while this window is closed, run auspex record as a user service: systemctl --user enable --now auspex-record")
                color: theme.dim; font.pixelSize: 13
            }
        }
        PlainText {
            Layout.fillWidth: true
            visible: root.gpuId >= 0 && !history.recording
            text: qsTr("Another auspex (likely the auspex-record service) is recording; this window reads its history.")
            color: theme.faint; font.pixelSize: 11
        }
    }
}

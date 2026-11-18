import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "Style.js" as S
import "Format.js" as F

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
    property int hoverIndex: -1
    property string notice

    readonly property var series: result.series || ({})
    readonly property int count: result.count || 0
    readonly property real step: result.step || 1
    readonly property var gpuInfo: {
        for (var i = 0; i < gpuList.length; i++) if (gpuList[i].id === gpuId) return gpuList[i]
        return null
    }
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
        if (span <= 86400) return Qt.formatDateTime(d, "HH:mm")
        if (span <= 30 * 86400) return Qt.formatDateTime(d, "MMM d HH:mm")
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
        interval: root.ranges[root.rangeIndex].seconds <= 86400 ? 5000 : 60000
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
                delegate: Rectangle {
                    required property var modelData
                    readonly property bool chosen: modelData.id === root.gpuId
                    height: 30
                    width: chip.implicitWidth + 24
                    radius: Math.min(15, theme.radius)
                    color: chosen ? Qt.rgba(1, 1, 1, 0.08) : chipHover.hovered ? Qt.rgba(1, 1, 1, 0.04) : "transparent"
                    border.color: chosen ? theme.accent : S.border
                    HoverHandler { id: chipHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: root.gpuId = modelData.id }
                    PlainText {
                        id: chip
                        anchors.centerIn: parent
                        text: qsTr("%1 · %2").arg(modelData.host).arg(modelData.name || modelData.vendor)
                        color: chosen ? S.text : S.dim
                        font.pixelSize: 12
                    }
                }
            }
            Item { width: 16; height: 30 }
            Repeater {
                model: root.ranges
                delegate: Rectangle {
                    required property var modelData
                    required property int index
                    readonly property bool chosen: index === root.rangeIndex && !root.zoomed
                    height: 30
                    width: rangeText.implicitWidth + 20
                    radius: Math.min(15, theme.radius)
                    color: chosen ? Qt.rgba(1, 1, 1, 0.08) : rangeHover.hovered ? Qt.rgba(1, 1, 1, 0.04) : "transparent"
                    border.color: chosen ? theme.accent : S.border
                    HoverHandler { id: rangeHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: root.setRange(index) }
                    PlainText { id: rangeText; anchors.centerIn: parent; text: modelData.label; color: chosen ? S.text : S.dim; font.pixelSize: 12 }
                }
            }
            Item { width: 16; height: 30 }
            Rectangle {
                height: 30
                width: exportText.implicitWidth + 20
                radius: Math.min(15, theme.radius)
                color: exportHover.hovered ? Qt.rgba(1, 1, 1, 0.04) : "transparent"
                border.color: S.border
                visible: root.gpuId >= 0
                HoverHandler { id: exportHover; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: root.exportCsv() }
                PlainText { id: exportText; anchors.centerIn: parent; text: qsTr("Export CSV"); color: S.dim; font.pixelSize: 12 }
            }
        }

        // Where we are, and how to get back.
        RowLayout {
            Layout.fillWidth: true
            visible: root.gpuId >= 0
            spacing: 12
            PlainText {
                text: qsTr("%1 – %2").arg(Qt.formatDateTime(new Date(root.from * 1000), "MMM d HH:mm"))
                                     .arg(Qt.formatDateTime(new Date(root.to * 1000), "MMM d HH:mm"))
                color: S.text; font.pixelSize: 13; font.weight: Font.DemiBold
            }
            PlainText { text: root.tierText(root.result.tier); color: S.dim; font.pixelSize: 12 }
            PlainText {
                visible: root.hoverIndex >= 0
                text: visible ? qsTr("at %1%2").arg(Qt.formatDateTime(new Date(root.hoverTime * 1000), root.to - root.from <= 86400 ? "HH:mm:ss" : "MMM d HH:mm"))
                                 .arg(root.result.top && root.result.top[root.hoverIndex] ? qsTr(" · %1 on the GPU").arg(root.result.top[root.hoverIndex]) : "") : ""
                color: theme.accent; font.pixelSize: 12
            }
            Item { Layout.fillWidth: true }
            PlainText {
                text: root.zoomed ? qsTr("Zoomed in · Backspace to zoom out · ← → to move") : qsTr("Drag across a graph to zoom in · [ ] to change the range")
                color: S.faint; font.pixelSize: 11
            }
        }
        PlainText {
            visible: root.notice !== ""
            text: root.notice
            color: S.dim; font.pixelSize: 12
            Layout.fillWidth: true
            elide: Text.ElideMiddle
        }

        // Totals for the span on screen.
        Rectangle {
            visible: root.gpuId >= 0
            Layout.fillWidth: true
            Layout.preferredHeight: Math.max(70, summaryFlow.implicitHeight + 28)
            color: S.panel
            border.color: S.border
            radius: theme.radius
            Flow {
                id: summaryFlow
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 14 }
                spacing: 34
                Stat { label: qsTr("Recorded"); value: F.duration(root.summary.seconds) }
                Stat { label: qsTr("Average busy"); value: F.pct(root.summary.busy_avg); color: S.gpu }
                Stat { label: qsTr("Peak busy"); value: F.pct(root.summary.busy_max) }
                Stat { label: qsTr("Average power"); value: F.watts(root.summary.power_avg) }
                Stat { label: qsTr("Peak power"); value: F.watts(root.summary.power_max) }
                Stat { label: qsTr("Energy"); value: root.energyText(root.summary.energy_j) }
                Stat { label: qsTr("Peak temperature"); value: F.temp(root.summary.temp_max) }
                Stat {
                    label: qsTr("Throttled")
                    value: F.missing(root.summary.throttled_s) ? "—" : F.duration(root.summary.throttled_s)
                    color: root.summary.throttled_s > 0 ? S.warn : S.text
                }
                Stat { label: qsTr("Average bandwidth"); value: F.pct(root.summary.bandwidth_avg) }
                Stat { label: qsTr("Peak GPU memory"); value: F.missing(root.summary.mem_max) ? "—" : qsTr("%1 GiB").arg(F.num(root.summary.mem_max, 1)) }
            }
        }

        GridLayout {
            visible: root.gpuId >= 0
            Layout.fillWidth: true
            columns: 2
            columnSpacing: 12
            rowSpacing: 12

            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Busy")
                note: qsTr("average, with the peak as the line")
                values: root.series.busy || []
                values2: root.series.busy_max || []
                line2Label: qsTr("peak")
                color: S.gpu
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
                color: S.text
                color2: S.gpu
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
                color: S.temperature
                color2: S.bad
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
                color: S.cpu
                color2: S.warn
                format: function (v) { return F.pct(v) }
            }
            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("Shader clock")
                values: root.series.mhz || []
                maximum: root.maxOf(root.series.mhz, 500) * 1.1
                color: S.gpu
                format: function (v) { return F.mhz(v) }
            }
            HistoryGraph {
                view: root
                Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.preferredHeight: 190
                title: qsTr("GPU memory")
                values: root.series.mem_gib || []
                maximum: root.maxOf(root.series.mem_gib, 1) * 1.2
                color: S.vram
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
                color: S.vram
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
                color: S.warn
                color2: S.bad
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
                    color: S.faint; font.pixelSize: 11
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
                    color: S.dim; font.pixelSize: 12
                }
                Repeater {
                    model: root.summary.top || []
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        spacing: 10
                        PlainText { text: modelData.name; color: S.text; font.pixelSize: 12; Layout.preferredWidth: 200; elide: Text.ElideRight }
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 6
                            radius: 3
                            color: S.track
                            Rectangle {
                                width: parent.width * Math.min(1, modelData.seconds / Math.max(1, root.summary.seconds || 1))
                                height: parent.height; radius: 3; color: S.gpu
                            }
                        }
                        PlainText { text: F.duration(modelData.seconds); color: S.dim; font.pixelSize: 12; Layout.preferredWidth: 80; horizontalAlignment: Text.AlignRight }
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
                color: S.text; font.pixelSize: 18; font.weight: Font.DemiBold
            }
            PlainText {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                text: qsTr("auspex records every GPU it watches, once a second, and keeps a year. To keep recording while this window is closed, run auspex record as a user service: systemctl --user enable --now auspex-record")
                color: S.dim; font.pixelSize: 13
            }
        }
        PlainText {
            Layout.fillWidth: true
            visible: root.gpuId >= 0 && !history.recording
            text: qsTr("Another auspex (likely the auspex-record service) is recording; this window reads its history.")
            color: S.faint; font.pixelSize: 11
        }
    }
}

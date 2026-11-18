import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "Style.js" as S
import "Format.js" as F

Panel {
    id: root
    property var host
    property string sortKey: "gpu_mem"
    readonly property var columns: [
        { key: "pid", label: qsTr("PID"), width: 80, align: Text.AlignLeft },
        { key: "name", label: qsTr("Name"), width: -1, align: Text.AlignLeft },
        { key: "cpu", label: qsTr("CPU"), width: 80, align: Text.AlignRight },
        { key: "gpu", label: qsTr("GPU"), width: 70, align: Text.AlignRight },
        { key: "gpu_mem", label: qsTr("GPU memory"), width: 110, align: Text.AlignRight },
        { key: "rss", label: qsTr("Memory"), width: 100, align: Text.AlignRight },
        { key: "runtime", label: qsTr("Running"), width: 100, align: Text.AlignRight }
    ]
    readonly property var rows: {
        var list = host && host.sample.processes ? host.sample.processes.slice() : []
        var key = sortKey
        list.sort(function (a, b) {
            if (key === "name") return a.name.localeCompare(b.name)
            if (key === "pid") return a.pid - b.pid
            return (b[key] || 0) - (a[key] || 0) || (b.cpu || 0) - (a.cpu || 0)
        })
        return list
    }

    function cycleSort() {
        var keys = ["gpu_mem", "cpu", "rss", "runtime"]
        sortKey = keys[(keys.indexOf(sortKey) + 1) % keys.length]
    }
    function cell(p, key) {
        switch (key) {
        case "pid": return "" + p.pid
        case "name": return p.name
        case "cpu": return F.pct(p.cpu, 1)
        case "gpu": return F.pct(p.gpu)
        case "gpu_mem": return p.gpu_mem ? F.bytes(p.gpu_mem) : "—"
        case "rss": return F.bytes(p.rss)
        case "runtime": return F.duration(p.runtime)
        }
        return ""
    }

    title: qsTr("Top processes")
    note: host && host.sample.process_count ? qsTr("%n processes · S changes the sort", "", host.sample.process_count) : ""

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 26
            spacing: 8
            Repeater {
                model: root.columns
                delegate: PlainText {
                    required property var modelData
                    Layout.preferredWidth: modelData.width
                    Layout.fillWidth: modelData.width < 0
                    text: modelData.label + (root.sortKey === modelData.key ? (modelData.key === "name" || modelData.key === "pid" ? " ▴" : " ▾") : "")
                    color: root.sortKey === modelData.key ? theme.accent : S.dim
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    horizontalAlignment: modelData.align
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.sortKey = modelData.key }
                }
            }
        }
        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: S.border }

        ListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            model: root.rows
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
            delegate: Rectangle {
                id: row
                required property var modelData
                required property int index
                width: list.width
                height: 26
                color: index % 2 ? "transparent" : Qt.rgba(1, 1, 1, 0.02)
                // A process holding GPU memory gets a tint, like TMOG's highlight.
                Rectangle {
                    anchors.fill: parent
                    color: S.gpu
                    opacity: row.modelData.gpu_mem ? 0.07 : 0
                }
                RowLayout {
                    anchors.fill: parent
                    spacing: 8
                    Repeater {
                        model: root.columns
                        delegate: PlainText {
                            required property var modelData
                            Layout.preferredWidth: modelData.width
                            Layout.fillWidth: modelData.width < 0
                            text: root.cell(row.modelData, modelData.key)
                            color: modelData.key === "gpu_mem" && row.modelData.gpu_mem ? S.gpu
                                 : modelData.key === "cpu" && row.modelData.cpu > 25 ? S.cpu : S.text
                            font.pixelSize: 12
                            horizontalAlignment: modelData.align
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
    }
}

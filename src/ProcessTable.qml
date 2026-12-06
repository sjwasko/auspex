import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "Style.js" as S
import "Format.js" as F

Panel {
    id: root
    property var host
    property string sortKey: "gpu_mem"
    property alias filter: filterInput.text
    property bool gpuOnly: false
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
        // Matches the name, the script tag or the PID, of what the agent sent.
        var q = filter.trim().toLowerCase()
        if (q !== "" || gpuOnly)
            list = list.filter(function (p) {
                if (gpuOnly && !(p.gpu_mem || p.gpu || p.kfd)) return false
                return q === "" || ((p.name || "") + " " + (p.cmd || "") + " " + p.pid).toLowerCase().indexOf(q) >= 0
            })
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
    note: !host || !host.sample.process_count ? ""
        : filter.trim() !== "" || gpuOnly ? qsTr("%1 match of %2 sent").arg(rows.length).arg((host.sample.processes || []).length)
        : qsTr("%n processes · S changes the sort", "", host.sample.process_count)

    // Filter and GPU toggle sit in the title row, so the table keeps its height.
    Row {
        parent: root
        anchors { right: parent.right; rightMargin: 16; top: parent.top; topMargin: 8 }
        spacing: 8
        Rectangle {
            width: 220; height: 26
            radius: Math.min(height / 2, theme.radius)
            color: theme.panelRaised
            border.color: filterInput.activeFocus ? theme.accent : theme.border
            TextInput {
                id: filterInput
                anchors { fill: parent; leftMargin: 10; rightMargin: 24 }
                verticalAlignment: TextInput.AlignVCenter
                color: theme.text
                selectionColor: theme.accent
                selectedTextColor: theme.accentForeground
                font.pixelSize: 12
                clip: true
                // Enter or Esc hands the keys back to the shortcuts.
                onAccepted: focus = false
                PlainText {
                    visible: filterInput.text === "" && !filterInput.activeFocus
                    anchors.verticalCenter: parent.verticalCenter
                    text: qsTr("Filter by name, script or PID")
                    color: theme.faint; font.pixelSize: 12
                }
            }
            PlainText {
                visible: filterInput.text !== ""
                anchors { right: parent.right; rightMargin: 9; verticalCenter: parent.verticalCenter }
                text: "×"
                color: clearHover.hovered ? theme.text : theme.dim
                font.pixelSize: 15
                HoverHandler { id: clearHover; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: filterInput.text = "" }
            }
        }
        Chip {
            text: qsTr("GPU only")
            clickable: true
            checked: root.gpuOnly
            onClicked: root.gpuOnly = !root.gpuOnly
            tip: qsTr("Only processes using the GPU or its memory")
        }
    }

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
                    color: root.sortKey === modelData.key ? theme.accentText : theme.dim
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    horizontalAlignment: modelData.align
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.sortKey = modelData.key }
                }
            }
        }
        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.border }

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
                color: index % 2 ? "transparent" : S.tint(theme.text, 0.025)
                // A process holding GPU memory gets a tint, like TMOG's highlight.
                Rectangle {
                    anchors.fill: parent
                    color: theme.gpu
                    opacity: row.modelData.gpu_mem ? 0.07 : 0
                }
                RowLayout {
                    anchors.fill: parent
                    spacing: 8
                    Repeater {
                        model: root.columns
                        // The name is followed by the agent's script tag
                        // (like fw_runner.py), dimmed, when it sent one.
                        delegate: RowLayout {
                            required property var modelData
                            readonly property string tag: modelData.key === "name" ? (row.modelData.cmd || "") : ""
                            Layout.preferredWidth: modelData.width
                            Layout.fillWidth: modelData.width < 0
                            spacing: 6
                            PlainText {
                                Layout.fillWidth: true
                                Layout.maximumWidth: parent.tag !== "" ? implicitWidth : Number.POSITIVE_INFINITY
                                text: root.cell(row.modelData, parent.modelData.key)
                                color: parent.modelData.key === "gpu_mem" && row.modelData.gpu_mem ? theme.gpu
                                     : parent.modelData.key === "cpu" && row.modelData.cpu > 25 ? theme.cpu
                                     : parent.modelData.key === "pid" ? theme.dim : theme.text
                                font.pixelSize: 12
                                horizontalAlignment: parent.modelData.align
                                elide: Text.ElideRight
                            }
                            PlainText {
                                visible: parent.tag !== ""
                                Layout.fillWidth: true
                                text: parent.tag
                                color: theme.faint
                                font.pixelSize: 11
                                elide: Text.ElideRight
                            }
                        }
                    }
                }
            }
        }
    }
}

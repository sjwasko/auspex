import QtQuick
import QtQuick.Layouts
import Auspex
import "Style.js" as S
import "Format.js" as F

// On an APU the CPU and GPU share one pool. The GPU has a small reserved
// carve-out (VRAM) and borrows the rest from system RAM through GTT, so a
// VRAM-only view badly understates what an AI model or render is using.
// A discrete card's VRAM is its own memory, so it gets its own bar. A Jetson
// shares one pool too, but its GPU driver shows the GPU's share only to
// root, so its bar is split the way a desktop's RAM is.
Panel {
    id: root
    property var host
    readonly property var mem: host && host.sample.memory ? host.sample.memory : ({})
    readonly property var procs: host && host.sample.processes ? host.sample.processes : []
    readonly property bool unified: !(host && host.hello.gpu) || host.hello.gpu.unified
    readonly property bool split: unified && ((mem.gtt_total || 0) + (mem.vram_total || 0)) > 0

    readonly property real vramTotal: mem.vram_total || 0
    readonly property real vramUsed: mem.vram_used || 0
    readonly property real gtt: mem.gtt_used || 0
    readonly property real total: (mem.total || 0) + (unified ? vramTotal : 0)
    readonly property real usedRam: Math.max(0, (mem.total || 0) - (mem.available || 0))
    readonly property real system: Math.max(0, usedRam - gtt)
    readonly property real cache: Math.min(mem.cached || 0, mem.available || 0)
    readonly property real free: Math.max(0, (mem.available || 0) - cache)
    readonly property real gpuHeadroom: unified && !split ? (mem.available || 0)
        : unified ? Math.max(0, Math.min((mem.gtt_total || 0) - gtt, mem.available || 0)) + Math.max(0, vramTotal - vramUsed)
        : Math.max(0, vramTotal - vramUsed)
    readonly property var biggest: {
        var best = null
        for (var i = 0; i < procs.length; i++)
            if (procs[i].gpu_mem && (!best || procs[i].gpu_mem > best.gpu_mem)) best = procs[i]
        return best
    }
    readonly property var biggestRss: {
        var best = null
        for (var i = 0; i < procs.length; i++)
            if (procs[i].rss && (!best || procs[i].rss > best.rss)) best = procs[i]
        return best
    }
    readonly property var segments: !split ? [
        { label: qsTr("Used"), bytes: usedRam, color: theme.cpu, detail: F.bytes(usedRam) },
        { label: qsTr("Cache"), bytes: cache, color: theme.cache, detail: F.bytes(cache) },
        { label: qsTr("Free"), bytes: free, color: theme.track, detail: F.bytes(free) }
    ] : [
        { label: qsTr("System"), bytes: system, color: theme.cpu, detail: F.bytes(system) },
        { label: qsTr("GPU (GTT)"), bytes: gtt, color: theme.gpu, detail: qsTr("%1 of %2").arg(F.bytes(gtt)).arg(F.bytes(mem.gtt_total)) },
        { label: qsTr("VRAM carve-out"), bytes: vramUsed, color: theme.vram, detail: qsTr("%1 of %2").arg(F.bytes(vramUsed)).arg(F.bytes(vramTotal)) },
        { label: qsTr("Reserved, idle"), bytes: Math.max(0, vramTotal - vramUsed), color: theme.dark ? Qt.darker(theme.vram, 2.6) : S.tint(theme.vram, 0.3), detail: "" },
        { label: qsTr("Cache"), bytes: cache, color: theme.cache, detail: F.bytes(cache) },
        { label: qsTr("Free"), bytes: free, color: theme.track, detail: F.bytes(free) }
    ]

    title: unified ? qsTr("Unified memory") : qsTr("Memory")
    note: total ? (unified && !split ? qsTr("%1 shared by CPU and GPU").arg(F.bytes(total))
                 : unified ? qsTr("%1 total").arg(F.bytes(total))
                           : qsTr("%1 RAM · %2 VRAM on the GPU").arg(F.bytes(total)).arg(F.bytes(vramTotal, 0))) : ""
    value: total ? qsTr("%1 / %2 GiB · %3").arg(F.gib(usedRam + (unified ? vramUsed : 0))).arg(F.gib(total))
                     .arg(F.pct(100 * (usedRam + (unified ? vramUsed : 0)) / total)) : "—"
    valueColor: theme.text
    // As tall as its content (the legend wraps on a narrow window), plus the title.
    implicitHeight: content.implicitHeight + 53

    ColumnLayout {
        id: content
        anchors.fill: parent
        spacing: 10

        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            PlainText { visible: !root.unified; text: qsTr("RAM"); color: theme.dim; font.pixelSize: 11; Layout.preferredWidth: 38 }
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: root.unified ? 22 : 14
            color: theme.track
            radius: Math.min(4, theme.radius)
            clip: true
            Row {
                anchors.fill: parent
                Repeater {
                    model: root.segments
                    delegate: Rectangle {
                        required property var modelData
                        width: root.total > 0 ? parent.width * modelData.bytes / root.total : 0
                        height: parent.height
                        color: modelData.color
                        Behavior on width { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }
                    }
                }
            }
        }
        }

        RowLayout {
            visible: !root.unified && root.vramTotal > 0
            Layout.fillWidth: true
            spacing: 10
            PlainText { text: qsTr("VRAM"); color: theme.dim; font.pixelSize: 11; Layout.preferredWidth: 38 }
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 14
                color: theme.track
                radius: Math.min(4, theme.radius)
                clip: true
                Rectangle {
                    width: root.vramTotal > 0 ? parent.width * root.vramUsed / root.vramTotal : 0
                    height: parent.height
                    color: theme.vram
                    Behavior on width { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }
                }
            }
            PlainText {
                text: qsTr("%1 of %2").arg(F.bytes(root.vramUsed)).arg(F.bytes(root.vramTotal, 0))
                color: theme.text; font.pixelSize: 12; font.weight: Font.DemiBold
            }
        }

        Flow {
            Layout.fillWidth: true
            spacing: 22
            Repeater {
                model: root.segments
                delegate: Row {
                    required property var modelData
                    visible: modelData.detail !== ""
                    spacing: 6
                    Rectangle { width: 10; height: 10; radius: Math.min(2, theme.radius); color: modelData.color; anchors.verticalCenter: parent.verticalCenter }
                    PlainText { text: modelData.label; color: theme.dim; font.pixelSize: 12 }
                    PlainText { text: modelData.detail; color: theme.text; font.pixelSize: 12; font.weight: Font.DemiBold }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 28
            Stat { label: root.unified && !root.split ? qsTr("Available") : root.unified ? qsTr("Room left for GPU") : qsTr("Free VRAM"); value: F.bytes(root.gpuHeadroom); color: theme.good }
            Stat {
                visible: !root.unified || root.split
                label: qsTr("Largest GPU user")
                value: root.biggest ? qsTr("%1 · %2").arg(root.biggest.cmd || root.biggest.name).arg(F.bytes(root.biggest.gpu_mem)) : "—"
            }
            Stat {
                visible: root.unified && !root.split
                label: qsTr("Largest process")
                value: root.biggestRss ? qsTr("%1 · %2").arg(root.biggestRss.cmd || root.biggestRss.name).arg(F.bytes(root.biggestRss.rss)) : "—"
            }
            Stat { label: qsTr("Swap"); value: root.mem.swap_total ? qsTr("%1 of %2").arg(F.bytes(root.mem.swap_used)).arg(F.bytes(root.mem.swap_total)) : qsTr("None"); color: (root.mem.swap_used || 0) > 1073741824 ? theme.warn : theme.text }
            Item { Layout.fillWidth: true }
            ColumnLayout {
                visible: !root.unified || root.split
                spacing: 2
                PlainText { text: root.unified ? qsTr("GPU memory, last 2 min") : qsTr("VRAM, last 2 min"); color: theme.dim; font.pixelSize: 11 }
                Graph {
                    gridColor: theme.grid
                    Layout.preferredWidth: 220
                    Layout.preferredHeight: 30
                    values: root.host ? root.host.gpuMemoryHistory : []
                    // Scaled to recent use, so a 3 GiB job is visible against a 110 GiB pool.
                    maximum: Math.max(1, Math.max.apply(null, root.host && root.host.gpuMemoryHistory.length ? root.host.gpuMemoryHistory : [0]) * 1.25)
                    color: theme.gpu
                }
            }
        }
    }
}

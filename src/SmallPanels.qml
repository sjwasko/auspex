import QtQuick
import QtQuick.Layouts
import Auspex
import "Style.js" as S
import "Format.js" as F

// The row of four small cards under the memory bar.
RowLayout {
    id: root
    property var host
    readonly property var sample: host ? host.sample : ({})
    readonly property var npu: sample.npu || null
    readonly property var gpu: sample.gpu || ({})
    readonly property var disk: sample.disks && sample.disks.length ? sample.disks[0] : null
    readonly property var fs: sample.root_fs || null
    readonly property var nets: sample.net || []
    readonly property var throttling: sample.throttling || []
    // Thermal throttling is red; a power cap (normal under load) is amber.
    readonly property bool thermal: S.anyThermal(throttling)
    readonly property color throttleColor: thermal ? theme.bad : theme.warn
    readonly property var info: host && host.hello.gpu ? host.hello.gpu : ({})
    readonly property bool unified: info.unified !== false
    readonly property bool tegra: info.vendor === "tegra"
    readonly property bool intel: info.vendor === "intel"
    readonly property bool apple: info.vendor === "apple"
    // Intel's RAPL and macOS's powermetrics are root-only.
    readonly property bool powerNeedsRoot: (intel || apple) && (gpu.power_w === null || gpu.power_w === undefined)
    // A Jetson draws tens of watts, not the 120 W of a Strix Halo.
    readonly property real powerScale: tegra ? Math.max(10, (gpu.cap_w || 25) * 1.2)
                                     : unified ? Math.max(140, gpu.cap_w || 0) : Math.max(10, (gpu.cap_w || 100) * 1.1)
    // CPU and graphics shares of the chip's power, where the SMU splits them.
    readonly property string powerSplit: {
        var parts = []
        if (!F.missing(gpu.cores_w)) parts.push(qsTr("CPU %1").arg(F.watts(gpu.cores_w)))
        if (!F.missing(gpu.gfx_w)) parts.push(qsTr("GFX %1").arg(F.watts(gpu.gfx_w)))
        return parts.length === 2 ? parts.join(" · ") : ""
    }
    readonly property real diskUsed: fs && fs.total ? fs.used / fs.total : 0
    function total(key) {
        var t = 0
        for (var i = 0; i < nets.length; i++) t += nets[i][key] || 0
        return t
    }
    spacing: 12

    Panel {
        visible: root.host && root.host.hello.npu === true
        Layout.fillWidth: true
        Layout.fillHeight: true
        title: qsTr("NPU")
        note: root.npu ? (root.npu.awake ? qsTr("awake") : qsTr("asleep")) : ""
        value: root.npu ? F.pct(root.npu.activity) : qsTr("None")
        valueColor: theme.npu
        ColumnLayout {
            anchors.fill: parent
            spacing: 6
            Graph {
                gridColor: theme.grid
                Layout.fillWidth: true
                Layout.fillHeight: true
                values: root.host ? root.host.npuHistory : []
                color: theme.npu
            }
            PlainText {
                text: !root.npu ? qsTr("No NPU found")
                     : qsTr("Power %1 · state %2").arg(F.watts(root.npu.power_w)).arg(root.npu.state || "—")
                color: theme.dim; font.pixelSize: 12
            }
        }
    }

    Panel {
        Layout.fillWidth: true
        Layout.fillHeight: true
        title: qsTr("Power")
        note: root.powerNeedsRoot ? qsTr("needs root") : root.powerSplit !== "" ? root.powerSplit
            : root.tegra ? qsTr("whole module") : root.unified ? qsTr("whole chip") : qsTr("GPU board")
        value: root.powerNeedsRoot ? "—" : root.gpu.power_w === null && !root.unified ? qsTr("No sensor") : F.watts(root.gpu.power_w !== undefined ? root.gpu.power_w : root.gpu.socket_w)
        valueColor: root.throttling.length ? root.throttleColor : theme.text
        ColumnLayout {
            anchors.fill: parent
            spacing: 6
            PlainText {
                visible: root.powerNeedsRoot
                Layout.fillWidth: true
                Layout.fillHeight: true
                verticalAlignment: Text.AlignVCenter
                wrapMode: Text.Wrap
                text: root.apple ? qsTr("macOS reports power only to root (powermetrics).")
                                 : qsTr("Intel's power counter (RAPL) is readable only by root.")
                color: theme.dim; font.pixelSize: 12
            }
            Graph {
                gridColor: theme.grid
                visible: !root.powerNeedsRoot
                Layout.fillWidth: true
                Layout.fillHeight: true
                values: root.host ? root.host.powerHistory : []
                // The graphics share as a line under the whole chip.
                values2: root.powerSplit !== "" ? (root.host.histories.gfxPower || []) : []
                maximum: root.powerScale
                color: theme.text
                color2: theme.gpu
            }
            PlainText {
                Layout.fillWidth: true
                text: root.throttling.length ? (root.thermal ? qsTr("Thermal throttling: %1") : qsTr("Power cap: %1")).arg(root.throttling.join(", "))
                     : root.tegra && root.gpu.power_mode ? qsTr("No throttling · mode %1").arg(root.gpu.power_mode)
                     : !root.unified && root.gpu.cap_w ? qsTr("No throttling · limit %1").arg(F.watts(root.gpu.cap_w)) : qsTr("No throttling")
                color: root.throttling.length ? root.throttleColor : theme.dim
                font.pixelSize: 12
                font.weight: root.throttling.length ? Font.DemiBold : Font.Normal
                elide: Text.ElideRight
            }
        }
    }

    Panel {
        Layout.fillWidth: true
        Layout.fillHeight: true
        title: qsTr("Disk")
        note: root.disk ? root.disk.name : ""
        value: root.disk ? F.pct(root.disk.active) : "—"
        valueColor: theme.disk
        // Over 90 % full is worth a look.
        border.color: root.diskUsed > 0.9 ? S.tint(theme.bad, 0.6) : theme.border
        ColumnLayout {
            anchors.fill: parent
            spacing: 6
            Meter { label: qsTr("Read"); value: F.rate(root.disk ? root.disk.read_bps : null); fraction: -1 }
            Meter { label: qsTr("Write"); value: F.rate(root.disk ? root.disk.write_bps : null); fraction: -1 }
            Item { Layout.fillHeight: true }
            Meter {
                label: qsTr("Space used")
                value: root.fs ? qsTr("%1 / %2").arg(F.bytes(root.fs.used, 0)).arg(F.bytes(root.fs.total, 0)) : "—"
                fraction: root.diskUsed
                color: root.diskUsed > 0.9 ? theme.bad : theme.disk
            }
        }
    }

    Panel {
        Layout.fillWidth: true
        Layout.fillHeight: true
        title: qsTr("Network")
        note: root.nets.length > 2 ? qsTr("%1 interfaces").arg(root.nets.length) : root.nets.length ? root.nets[0].name : ""
        // Received on every interface together.
        value: root.nets.length ? qsTr("↓ %1").arg(F.rate(root.total("rx_bps"))) : "—"
        valueColor: theme.net
        ColumnLayout {
            anchors.fill: parent
            spacing: 6
            Repeater {
                model: root.nets.slice(0, 2)
                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 8
                    PlainText { text: modelData.name; color: theme.dim; font.pixelSize: 12; Layout.fillWidth: true; elide: Text.ElideRight }
                    PlainText {
                        text: qsTr("↓ %1   ↑ %2").arg(F.rate(modelData.rx_bps)).arg(F.rate(modelData.tx_bps))
                        color: theme.text; font.pixelSize: 12; font.weight: Font.DemiBold
                    }
                }
            }
            Item { Layout.fillHeight: true }
        }
    }
}

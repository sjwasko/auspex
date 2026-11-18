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
    spacing: 12

    Panel {
        visible: root.host && root.host.hello.npu === true
        Layout.fillWidth: true
        Layout.fillHeight: true
        title: qsTr("NPU")
        note: root.npu ? (root.npu.awake ? qsTr("awake") : qsTr("asleep")) : ""
        value: root.npu ? F.pct(root.npu.activity) : qsTr("None")
        valueColor: S.npu
        ColumnLayout {
            anchors.fill: parent
            spacing: 6
            Graph {
                Layout.fillWidth: true
                Layout.fillHeight: true
                values: root.host ? root.host.npuHistory : []
                color: S.npu
            }
            PlainText {
                text: !root.npu ? qsTr("No NPU found")
                     : qsTr("Power %1 · state %2").arg(F.watts(root.npu.power_w)).arg(root.npu.state || "—")
                color: S.dim; font.pixelSize: 12
            }
        }
    }

    Panel {
        Layout.fillWidth: true
        Layout.fillHeight: true
        title: qsTr("Power")
        note: root.powerNeedsRoot ? qsTr("needs root") : root.tegra ? qsTr("whole module") : root.unified ? qsTr("whole chip") : qsTr("GPU board")
        value: root.powerNeedsRoot ? "—" : root.gpu.power_w === null && !root.unified ? qsTr("No sensor") : F.watts(root.gpu.power_w !== undefined ? root.gpu.power_w : root.gpu.socket_w)
        valueColor: root.throttling.length ? S.warn : S.text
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
                color: S.dim; font.pixelSize: 12
            }
            Graph {
                visible: !root.powerNeedsRoot
                Layout.fillWidth: true
                Layout.fillHeight: true
                values: root.host ? root.host.powerHistory : []
                maximum: root.powerScale
                color: root.throttling.length ? S.warn : S.text
            }
            PlainText {
                Layout.fillWidth: true
                text: root.throttling.length ? qsTr("Throttling: %1").arg(root.throttling.join(", "))
                     : root.tegra && root.gpu.power_mode ? qsTr("No throttling · mode %1").arg(root.gpu.power_mode)
                     : !root.unified && root.gpu.cap_w ? qsTr("No throttling · limit %1").arg(F.watts(root.gpu.cap_w)) : qsTr("No throttling")
                color: root.throttling.length ? S.warn : S.dim
                font.pixelSize: 12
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
        valueColor: S.disk
        ColumnLayout {
            anchors.fill: parent
            spacing: 6
            Meter { label: qsTr("Read"); value: F.rate(root.disk ? root.disk.read_bps : null); fraction: -1 }
            Meter { label: qsTr("Write"); value: F.rate(root.disk ? root.disk.write_bps : null); fraction: -1 }
            Item { Layout.fillHeight: true }
            Meter {
                label: qsTr("Space used")
                value: root.fs ? qsTr("%1 / %2").arg(F.bytes(root.fs.used, 0)).arg(F.bytes(root.fs.total, 0)) : "—"
                fraction: root.fs ? root.fs.used / root.fs.total : 0
                color: S.disk
            }
        }
    }

    Panel {
        Layout.fillWidth: true
        Layout.fillHeight: true
        title: qsTr("Network")
        note: root.nets.length ? root.nets[0].name : ""
        ColumnLayout {
            anchors.fill: parent
            spacing: 6
            Repeater {
                model: root.nets.slice(0, 2)
                delegate: ColumnLayout {
                    required property var modelData
                    spacing: 2
                    PlainText { text: modelData.name; color: S.dim; font.pixelSize: 11 }
                    PlainText {
                        text: qsTr("↓ %1   ↑ %2").arg(F.rate(modelData.rx_bps)).arg(F.rate(modelData.tx_bps))
                        color: S.text; font.pixelSize: 13; font.weight: Font.DemiBold
                    }
                }
            }
            Item { Layout.fillHeight: true }
        }
    }
}

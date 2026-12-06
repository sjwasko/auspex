import QtQuick
import QtQuick.Layouts
import Auspex
import "Style.js" as S
import "Format.js" as F

// The overview's GPU card. The graph and first two meters are the same for
// every GPU; the rest follow what the vendor reports.
Panel {
    id: root
    property var host
    readonly property var gpu: host && host.sample.gpu ? host.sample.gpu : ({})
    readonly property var mem: host && host.sample.memory ? host.sample.memory : ({})
    readonly property var hello: host ? host.hello : ({})
    readonly property var info: hello.gpu || ({})
    readonly property bool nvidia: info.vendor === "nvidia"
    readonly property bool tegra: info.vendor === "tegra"
    readonly property bool intel: info.vendor === "intel"
    readonly property bool apple: info.vendor === "apple"
    function engine(name) {
        var list = gpu.engines || []
        for (var i = 0; i < list.length; i++) if (list[i].name === name) return list[i].busy
        return null
    }
    readonly property var hist: host ? host.histories : ({})

    title: hello.gpu_name ? qsTr("GPU · %1").arg(hello.gpu_name) : qsTr("GPU")
    value: F.pct(gpu.busy)
    valueColor: theme.gpu

    ColumnLayout {
        anchors.fill: parent
        spacing: 9

        // What the two lines are; the second follows the vendor.
        Row {
            spacing: 14
            Repeater {
                model: [[qsTr("Busy"), theme.gpu],
                        [root.nvidia ? qsTr("Memory controller") : root.apple ? qsTr("Renderer") : qsTr("Media engine"), theme.vram]]
                delegate: Row {
                    required property var modelData
                    spacing: 5
                    Rectangle { width: 12; height: 2; color: modelData[1]; anchors.verticalCenter: parent.verticalCenter }
                    PlainText { text: modelData[0]; color: theme.dim; font.pixelSize: 11 }
                }
            }
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 64
            color: theme.graphBack
            border.color: theme.frame
            radius: Math.min(3, theme.radius)
            Graph {
                gridColor: theme.grid
                anchors { fill: parent; margins: 1 }
                values: root.host ? root.host.gpuHistory : []
                values2: root.nvidia ? (root.hist.memBusy || []) : root.apple ? (root.hist.renderer || []) : (root.hist.media || [])
                color: theme.gpu
                color2: theme.vram
                offset: root.host ? root.host.sampleCount : 0
            }
        }

        Meter {
            visible: !root.apple || root.gpu.mhz !== null && root.gpu.mhz !== undefined
            label: qsTr("Shader clock")
            value: root.hello.gpu_max_mhz ? qsTr("%1 / %2").arg(F.num(root.gpu.mhz)).arg(F.mhz(root.hello.gpu_max_mhz)) : F.mhz(root.gpu.mhz)
            fraction: root.hello.gpu_max_mhz ? (root.gpu.mhz || 0) / root.hello.gpu_max_mhz : -1
            color: theme.gpu
        }
        Meter {
            visible: !root.apple
            label: root.intel ? qsTr("CPU package") : qsTr("Temperature")
            value: root.gpu.fan !== null && root.gpu.fan !== undefined
                   ? qsTr("%1 · fan %2").arg(F.temp(root.gpu.temp_c)).arg(F.pct(root.gpu.fan)) : F.temp(root.gpu.temp_c)
            fraction: (root.gpu.temp_c || 0) / 100
            color: root.gpu.temp_c > 90 ? theme.bad : theme.gpu
        }
        // AMD APUs split out the graphics share of the chip's power; a
        // Jetson has one rail for its CPU, GPU and vision engines together.
        // NVIDIA reports the board against its limit, when it has a sensor.
        Meter {
            visible: !root.nvidia && !root.intel && !root.apple
            label: root.tegra ? qsTr("CPU+GPU rail") : qsTr("Graphics power")
            value: F.watts(root.gpu.gfx_w)
            fraction: root.gpu.socket_w ? (root.gpu.gfx_w || 0) / root.gpu.socket_w : -1
            color: theme.gpu
        }
        Meter {
            visible: root.nvidia
            label: qsTr("Board power")
            value: root.gpu.power_w !== null && root.gpu.power_w !== undefined
                   ? qsTr("%1 / %2").arg(F.watts(root.gpu.power_w)).arg(F.watts(root.gpu.cap_w))
                   : qsTr("no sensor · limit %1").arg(F.watts(root.gpu.cap_w))
            fraction: root.gpu.power_w && root.gpu.cap_w ? root.gpu.power_w / root.gpu.cap_w : (root.gpu.power_w === null ? -1 : 0)
            color: theme.gpu
        }
        // Apple's two GPU stages, and the memory Metal holds.
        Meter {
            visible: root.apple
            label: qsTr("Renderer")
            value: F.pct(root.gpu.renderer)
            fraction: (root.gpu.renderer || 0) / 100
            color: theme.gpu
        }
        Meter {
            visible: root.apple
            label: qsTr("Tiler")
            value: F.pct(root.gpu.tiler)
            fraction: (root.gpu.tiler || 0) / 100
            color: theme.gpu
        }
        Meter {
            visible: root.apple
            label: qsTr("GPU memory")
            value: qsTr("%1 of %2").arg(F.bytes(root.mem.gtt_used)).arg(F.bytes(root.mem.total, 0))
            fraction: root.mem.total ? (root.mem.gtt_used || 0) / root.mem.total : 0
            color: theme.vram
        }
        // Root only (powermetrics): right-click the host to watch as root.
        Meter {
            visible: root.apple && (root.gpu.power_w === null || root.gpu.power_w === undefined)
            label: qsTr("Clock · power")
            value: qsTr("need root on macOS")
            fraction: -1
            color: theme.gpu
        }
        Meter {
            visible: root.apple && root.gpu.power_w !== null && root.gpu.power_w !== undefined
            label: qsTr("GPU · chip power")
            value: qsTr("%1 · %2").arg(F.watts(root.gpu.gfx_w)).arg(F.watts(root.gpu.power_w))
            fraction: root.gpu.power_w ? (root.gpu.gfx_w || 0) / root.gpu.power_w : -1
            color: theme.gpu
        }
        Meter {
            visible: !root.apple
            label: root.nvidia ? qsTr("Encode · decode") : root.tegra ? qsTr("Video engines") : root.intel ? qsTr("Video engine") : qsTr("Media engine")
            value: root.nvidia ? qsTr("%1 · %2").arg(F.pct(root.gpu.enc)).arg(F.pct(root.gpu.dec)) : F.pct(root.gpu.media)
            fraction: (root.gpu.media || 0) / 100
            color: theme.vram
        }
        Meter {
            visible: root.tegra
            label: qsTr("Module power")
            value: root.gpu.power_mode ? qsTr("%1 · %2").arg(F.watts(root.gpu.power_w)).arg(root.gpu.power_mode) : F.watts(root.gpu.power_w)
            fraction: root.gpu.cap_w ? (root.gpu.power_w || 0) / root.gpu.cap_w : -1
            color: theme.gpu
        }
        // Intel's engine time is read from our own processes' DRM fdinfo;
        // the system-wide counters need root.
        Meter {
            visible: root.intel && root.gpu.power_w !== null && root.gpu.power_w !== undefined
            label: qsTr("Graphics · package")
            value: qsTr("%1 · %2").arg(F.watts(root.gpu.gfx_w)).arg(F.watts(root.gpu.power_w))
            fraction: root.gpu.power_w ? (root.gpu.gfx_w || 0) / root.gpu.power_w : -1
            color: theme.gpu
        }
        Meter {
            visible: root.intel
            label: qsTr("Render (yours)")
            value: F.pct(root.engine("render"))
            fraction: (root.engine("render") || 0) / 100
            color: theme.gpu
        }
        Meter {
            visible: !root.nvidia && !root.tegra && !root.intel && !root.apple
            label: qsTr("Memory traffic")
            value: root.gpu.dram_read_mbs === null || root.gpu.dram_read_mbs === undefined ? "—"
                 : root.gpu.dram_pct !== null && root.gpu.dram_pct !== undefined
                   ? qsTr("%1 GB/s · %2").arg(F.num((root.gpu.dram_read_mbs + root.gpu.dram_write_mbs) / 1000, 1)).arg(F.pct(root.gpu.dram_pct))
                   : qsTr("R %1  W %2 GB/s").arg(F.num(root.gpu.dram_read_mbs / 1000, 1)).arg(F.num(root.gpu.dram_write_mbs / 1000, 1))
            // Against the memory's peak, from the agent (256 GB/s on Strix Halo).
            fraction: root.gpu.dram_pct !== null && root.gpu.dram_pct !== undefined ? root.gpu.dram_pct / 100 : -1
            color: theme.cpu
        }
        Meter {
            visible: root.nvidia
            label: qsTr("VRAM")
            value: root.mem.vram_total ? qsTr("%1 / %2").arg(F.bytes(root.mem.vram_used)).arg(F.bytes(root.mem.vram_total, 0)) : "—"
            fraction: root.mem.vram_total ? root.mem.vram_used / root.mem.vram_total : 0
            color: theme.vram
        }
    }
}

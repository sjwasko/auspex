import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Halo
import "Style.js" as S
import "Format.js" as F

// Everything the SMU reports about the GPU side of the chip: clocks for each
// domain, temperatures, power, throttling, the NPU, and who holds GPU memory.
Flickable {
    id: root
    property var host
    readonly property var sample: host ? host.sample : ({})
    readonly property var gpu: sample.gpu || ({})
    readonly property var mem: sample.memory || ({})
    readonly property var npu: sample.npu || null
    readonly property var hello: host ? host.hello : ({})
    readonly property var dpm: hello.dpm || ({})
    readonly property var hist: host ? host.histories : ({})
    readonly property var clocks: gpu.clocks || ({})
    readonly property real gpuMemUsed: (mem.gtt_used || 0) + (mem.vram_used || 0)
    readonly property var gpuProcs: (sample.processes || []).filter(function (p) { return p.gpu_mem })
                                      .sort(function (a, b) { return b.gpu_mem - a.gpu_mem })

    // Seconds each throttle reason was active over the history window.
    readonly property var throttleSeconds: {
        var counts = {}
        var history = host ? host.throttleHistory : []
        for (var i = 0; i < history.length; i++)
            for (var j = 0; j < history[i].length; j++)
                counts[history[i][j]] = (counts[history[i][j]] || 0) + 1
        return counts
    }
    readonly property var throttleKinds: ["Power (sustained)", "Power (fast)", "Power (slow)", "Thermal (CPU)", "Thermal (GPU)", "Thermal (SoC)", "PROCHOT"]

    function levels(name) { return dpm[name] && dpm[name].length ? dpm[name].join(" · ") : "" }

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

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 70
            color: S.panel
            border.color: S.border
            radius: theme.radius
            Flow {
                anchors { fill: parent; margins: 14 }
                spacing: 34
                Stat { label: qsTr("Busy"); value: F.pct(root.gpu.busy); color: S.gpu }
                Stat { label: qsTr("Shader clock"); value: F.mhz(root.gpu.mhz) }
                Stat { label: qsTr("Edge · graphics · SoC"); value: qsTr("%1 · %2 · %3").arg(F.temp(root.gpu.temp_c)).arg(F.temp(root.gpu.temp_gfx_c)).arg(F.temp(root.gpu.temp_soc_c)) }
                Stat { label: qsTr("Graphics power"); value: F.watts(root.gpu.gfx_w) }
                Stat { label: qsTr("Whole chip"); value: F.watts(root.gpu.socket_w) }
                Stat { label: qsTr("Media engine"); value: F.pct(root.gpu.media) }
                Stat { label: qsTr("GPU memory"); value: F.bytes(root.gpuMemUsed); color: S.gpu }
                Stat {
                    label: qsTr("Memory traffic")
                    value: root.gpu.dram_read_mbs === undefined || root.gpu.dram_read_mbs === null ? "—"
                         : qsTr("%1 GB/s").arg(F.num((root.gpu.dram_read_mbs + root.gpu.dram_write_mbs) / 1000, 1))
                }
            }
        }

        GridLayout {
            Layout.fillWidth: true
            columns: 2
            columnSpacing: 12
            rowSpacing: 12

            Panel {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.preferredHeight: 190
                title: qsTr("Busy")
                note: qsTr("with media engine as the line")
                value: F.pct(root.gpu.busy)
                valueColor: S.gpu
                Graph {
                    anchors.fill: parent
                    values: root.host ? root.host.gpuHistory : []
                    values2: root.hist.media || []
                    color: S.gpu
                    color2: S.vram
                }
            }
            Panel {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.preferredHeight: 190
                title: qsTr("Shader clock")
                note: root.hello.gpu_max_mhz ? qsTr("of %1").arg(F.mhz(root.hello.gpu_max_mhz)) : ""
                value: F.mhz(root.gpu.mhz)
                Graph {
                    anchors.fill: parent
                    values: root.hist.gpuClock || []
                    maximum: root.hello.gpu_max_mhz || 3000
                    color: S.gpu
                }
            }
            Panel {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.preferredHeight: 190
                title: qsTr("Power")
                note: qsTr("whole chip, with graphics as the line")
                value: F.watts(root.gpu.socket_w)
                Graph {
                    anchors.fill: parent
                    values: root.host ? root.host.powerHistory : []
                    values2: root.hist.gfxPower || []
                    maximum: Math.max(140, root.gpu.cap_w || 0)
                    color: S.text
                    color2: S.gpu
                }
            }
            Panel {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.preferredHeight: 190
                title: qsTr("Memory traffic")
                note: qsTr("reads, with writes as the line")
                value: root.gpu.dram_read_mbs === undefined || root.gpu.dram_read_mbs === null ? "—"
                     : qsTr("R %1  W %2 GB/s").arg(F.num(root.gpu.dram_read_mbs / 1000, 1)).arg(F.num(root.gpu.dram_write_mbs / 1000, 1))
                Graph {
                    anchors.fill: parent
                    values: root.hist.dramRead || []
                    values2: root.hist.dramWrite || []
                    // Scaled to the busiest moment, with room above it.
                    maximum: Math.max(1000, Math.max.apply(null, (root.hist.dramRead || [0]).concat(root.hist.dramWrite || [0]).filter(function (v) { return !isNaN(v) })) * 1.2)
                    color: S.cpu
                    color2: S.warn
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 250
            spacing: 12

            Panel {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.fillHeight: true
                title: qsTr("Clocks")
                note: qsTr("now, and the steps the driver can choose")
                ColumnLayout {
                    anchors.fill: parent
                    spacing: 7
                    Repeater {
                        model: [
                            { label: qsTr("Shader"), now: root.gpu.mhz, levels: root.levels("sclk") },
                            { label: qsTr("Memory"), now: root.clocks.uclk, levels: root.levels("mclk") },
                            { label: qsTr("Fabric"), now: root.clocks.fclk, levels: root.levels("fclk") },
                            { label: qsTr("SoC"), now: root.clocks.soc, levels: root.levels("socclk") },
                            { label: qsTr("Video"), now: root.clocks.vclk, levels: "" },
                            { label: qsTr("Video processing"), now: root.clocks.vpe, levels: "" },
                            { label: qsTr("NPU"), now: root.clocks.ipu, levels: "" }
                        ]
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 10
                            Text { text: modelData.label; color: S.dim; font.pixelSize: 12; Layout.preferredWidth: 110 }
                            Text { text: F.mhz(modelData.now); color: S.text; font.pixelSize: 12; font.weight: Font.DemiBold; Layout.preferredWidth: 80; horizontalAlignment: Text.AlignRight }
                            Text { text: modelData.levels; color: S.faint; font.pixelSize: 11; elide: Text.ElideRight; Layout.fillWidth: true }
                        }
                    }
                }
            }

            Panel {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.fillHeight: true
                title: qsTr("Throttling")
                note: qsTr("seconds active in the last 2 min")
                ColumnLayout {
                    anchors.fill: parent
                    spacing: 7
                    Repeater {
                        model: root.throttleKinds
                        delegate: RowLayout {
                            required property var modelData
                            readonly property int seconds: root.throttleSeconds[modelData] || 0
                            readonly property bool now: (root.sample.throttling || []).indexOf(modelData) >= 0
                            Layout.fillWidth: true
                            spacing: 10
                            Rectangle { width: 8; height: 8; radius: 4; color: now ? S.warn : seconds ? Qt.darker(S.warn, 2) : S.track }
                            Text { text: qsTranslate("Throttle", modelData); color: now ? S.warn : S.dim; font.pixelSize: 12; Layout.preferredWidth: 130 }
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 5
                                radius: 2
                                color: S.track
                                Rectangle {
                                    width: parent.width * Math.min(1, seconds / Math.max(1, root.host ? root.host.throttleHistory.length : 1))
                                    height: parent.height; radius: 2; color: S.warn
                                }
                            }
                            Text { text: qsTr("%1 s").arg(seconds); color: S.text; font.pixelSize: 12; Layout.preferredWidth: 44; horizontalAlignment: Text.AlignRight }
                        }
                    }
                }
            }

            Panel {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.fillHeight: true
                title: qsTr("NPU")
                note: root.npu ? (root.npu.awake ? qsTr("awake") : qsTr("asleep")) : ""
                value: root.npu ? F.pct(root.npu.activity) : qsTr("None")
                valueColor: S.npu
                ColumnLayout {
                    anchors.fill: parent
                    spacing: 8
                    Text { text: qsTr("Activity per column"); color: S.dim; font.pixelSize: 11 }
                    Row {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 70
                        spacing: 6
                        Repeater {
                            model: root.npu && root.npu.columns ? root.npu.columns : []
                            delegate: Rectangle {
                                required property var modelData
                                width: (parent.width - 6 * 7) / 8
                                height: parent.height
                                radius: Math.min(3, theme.radius)
                                color: S.track
                                Rectangle {
                                    anchors.bottom: parent.bottom
                                    width: parent.width
                                    height: parent.height * Math.max(0.03, Math.min(1, (modelData || 0) / 100))
                                    radius: parent.radius
                                    color: S.npu
                                }
                            }
                        }
                    }
                    Meter { label: qsTr("Clock"); value: F.mhz(root.npu ? root.npu.mhz : null); fraction: -1 }
                    Meter { label: qsTr("Power"); value: F.watts(root.npu ? root.npu.power_w : null); fraction: -1 }
                    Meter {
                        label: qsTr("Memory traffic")
                        value: root.npu && root.npu.read_mbs !== null && root.npu.read_mbs !== undefined
                               ? qsTr("R %1  W %2 MB/s").arg(F.num(root.npu.read_mbs)).arg(F.num(root.npu.write_mbs)) : "—"
                        fraction: -1
                    }
                }
            }
        }

        Panel {
            Layout.fillWidth: true
            Layout.preferredHeight: 64 + Math.max(1, root.gpuProcs.length) * 26
            title: qsTr("GPU memory by process")
            note: qsTr("your own processes; others need root to read")
            value: qsTr("%1 GTT · %2 VRAM").arg(F.bytes(root.mem.gtt_used)).arg(F.bytes(root.mem.vram_used))
            valueColor: S.gpu
            ColumnLayout {
                anchors.fill: parent
                spacing: 0
                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 22
                    spacing: 8
                    Repeater {
                        model: [[qsTr("PID"), 80], [qsTr("Name"), -1], [qsTr("GTT"), 110], [qsTr("VRAM"), 110], [qsTr("Total"), 110], [qsTr("CPU"), 70]]
                        delegate: Text {
                            required property var modelData
                            text: modelData[0]
                            color: S.dim; font.pixelSize: 11; font.weight: Font.DemiBold
                            Layout.preferredWidth: modelData[1]
                            Layout.fillWidth: modelData[1] < 0
                            horizontalAlignment: modelData[1] < 0 || modelData[0] === qsTr("PID") ? Text.AlignLeft : Text.AlignRight
                        }
                    }
                }
                Text {
                    visible: root.gpuProcs.length === 0
                    text: qsTr("No process of yours holds GPU memory.")
                    color: S.dim; font.pixelSize: 12
                    Layout.topMargin: 4
                }
                Repeater {
                    model: root.gpuProcs
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.preferredHeight: 26
                        spacing: 8
                        Text { text: "" + modelData.pid; color: S.text; font.pixelSize: 12; Layout.preferredWidth: 80 }
                        Text { text: modelData.name; color: S.text; font.pixelSize: 12; Layout.fillWidth: true; elide: Text.ElideRight }
                        Text { text: F.bytes(modelData.gpu_gtt); color: S.gpu; font.pixelSize: 12; Layout.preferredWidth: 110; horizontalAlignment: Text.AlignRight }
                        Text { text: F.bytes(modelData.gpu_vram); color: S.vram; font.pixelSize: 12; Layout.preferredWidth: 110; horizontalAlignment: Text.AlignRight }
                        Text { text: F.bytes(modelData.gpu_mem); color: S.text; font.pixelSize: 12; font.weight: Font.DemiBold; Layout.preferredWidth: 110; horizontalAlignment: Text.AlignRight }
                        Text { text: F.pct(modelData.cpu, 1); color: S.text; font.pixelSize: 12; Layout.preferredWidth: 70; horizontalAlignment: Text.AlignRight }
                    }
                }
            }
        }
    }
}

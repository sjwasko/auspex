import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Halo
import "Style.js" as S
import "Format.js" as F

// Everything the GPU reports. Graphs, clocks and throttling are shared by
// every vendor; the stat row, the fourth graph, the device/NPU card and the
// process columns follow what this GPU can tell us.
Flickable {
    id: root
    property var host
    readonly property var sample: host ? host.sample : ({})
    readonly property var gpu: sample.gpu || ({})
    readonly property var mem: sample.memory || ({})
    readonly property var npu: sample.npu || null
    readonly property var hello: host ? host.hello : ({})
    readonly property var info: hello.gpu || ({})
    readonly property bool nvidia: info.vendor === "nvidia"
    readonly property bool tegra: info.vendor === "tegra"
    readonly property bool intel: info.vendor === "intel"
    readonly property bool amd: !nvidia && !tegra && !intel
    // AMD APUs split each process's memory into GTT and VRAM; Intel and
    // discrete cards get one memory column and a GPU % column.
    readonly property bool splitColumns: unified && amd
    function engine(name) {
        var list = gpu.engines || []
        for (var i = 0; i < list.length; i++) if (list[i].name === name) return list[i].busy
        return null
    }
    readonly property bool unified: info.unified !== false
    readonly property var hist: host ? host.histories : ({})
    readonly property int offset: host ? host.sampleCount : 0
    readonly property real gpuMemUsed: unified ? (mem.gtt_used || 0) + (mem.vram_used || 0) : (mem.vram_used || 0)
    readonly property var gpuProcs: (sample.processes || []).filter(function (p) { return p.gpu_mem || p.gpu })
                                      .sort(function (a, b) { return (b.gpu_mem || 0) - (a.gpu_mem || 0) || (b.gpu || 0) - (a.gpu || 0) })
    readonly property bool hasPower: gpu.power_w !== null && gpu.power_w !== undefined
    readonly property real powerScale: tegra ? Math.max(10, (gpu.cap_w || 25) * 1.2)
                                     : unified ? Math.max(140, gpu.cap_w || 0) : Math.max(10, (gpu.cap_w || 100) * 1.1)

    // Seconds each throttle reason was active over the history window.
    readonly property var throttleSeconds: {
        var counts = {}
        var history = host ? host.throttleHistory : []
        for (var i = 0; i < history.length; i++)
            for (var j = 0; j < history[i].length; j++)
                counts[history[i][j]] = (counts[history[i][j]] || 0) + 1
        return counts
    }

    function clockLevels(row) {
        if (row.asleep) return row.max ? qsTr("asleep · max %1").arg(F.mhz(row.max)) : qsTr("asleep")
        if (row.levels && row.levels.length) return row.levels.join(" · ")
        if (row.max) return qsTr("max %1").arg(F.mhz(row.max))
        return ""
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
                Stat {
                    visible: root.amd
                    label: qsTr("Edge · graphics · SoC")
                    value: qsTr("%1 · %2 · %3").arg(F.temp(root.gpu.temp_c)).arg(F.temp(root.gpu.temp_gfx_c)).arg(F.temp(root.gpu.temp_soc_c))
                }
                Stat { visible: root.nvidia; label: qsTr("Temperature"); value: F.temp(root.gpu.temp_c) }
                Stat {
                    visible: root.tegra
                    label: qsTr("GPU · CPU · junction")
                    value: qsTr("%1 · %2 · %3").arg(F.temp(root.gpu.temp_c)).arg(F.temp(root.gpu.temp_cpu_c)).arg(F.temp(root.gpu.temp_tj_c))
                }
                Stat {
                    visible: root.nvidia || root.tegra
                    label: qsTr("Fan")
                    value: root.gpu.fan_rpm ? qsTr("%1 · %2 rpm").arg(F.pct(root.gpu.fan)).arg(F.num(root.gpu.fan_rpm)) : F.pct(root.gpu.fan)
                }
                Stat { visible: root.nvidia; label: qsTr("Performance state"); value: root.gpu.pstate || "—" }
                Stat { visible: root.tegra; label: qsTr("Power mode"); value: root.gpu.power_mode || "—" }
                Stat { visible: root.intel; label: qsTr("Requested clock"); value: F.mhz(root.gpu.req_mhz) }
                Stat { visible: root.intel; label: qsTr("CPU package"); value: F.temp(root.gpu.temp_c) }
                // Engine time from our own processes' fdinfo; the
                // system-wide counters (the i915 PMU) need root.
                Repeater {
                    model: root.intel ? (root.gpu.engines || []) : []
                    delegate: Stat {
                        required property var modelData
                        label: qsTr("%1 (yours)").arg(modelData.name)
                        value: F.pct(modelData.busy)
                    }
                }
                Stat { visible: root.amd; label: qsTr("Graphics power"); value: F.watts(root.gpu.gfx_w) }
                // A Jetson's INA3221 rails: the module's input first, then
                // CPU, GPU and vision engines together, then the rest of the SoC.
                Repeater {
                    model: root.tegra ? (root.gpu.rails || []) : []
                    delegate: Stat {
                        required property var modelData
                        label: modelData.name
                        value: F.watts(modelData.w)
                    }
                }
                Stat {
                    visible: !root.tegra && !root.intel
                    label: root.unified ? qsTr("Whole chip") : qsTr("Board power")
                    value: root.hasPower ? (root.gpu.cap_w ? qsTr("%1 / %2").arg(F.watts(root.gpu.power_w)).arg(F.watts(root.gpu.cap_w)) : F.watts(root.gpu.power_w))
                                         : qsTr("no sensor")
                }
                Stat {
                    visible: !root.intel
                    label: root.nvidia ? qsTr("Encode · decode") : root.tegra ? qsTr("Video engines awake") : qsTr("Media engine")
                    value: root.nvidia ? qsTr("%1 · %2").arg(F.pct(root.gpu.enc)).arg(F.pct(root.gpu.dec)) : F.pct(root.gpu.media)
                }
                Stat {
                    visible: !root.tegra && !root.intel
                    label: root.unified ? qsTr("GPU memory") : qsTr("VRAM")
                    value: root.unified ? F.bytes(root.gpuMemUsed) : qsTr("%1 / %2").arg(F.bytes(root.mem.vram_used)).arg(F.bytes(root.mem.vram_total, 0))
                    color: S.gpu
                }
                Stat { visible: root.nvidia; label: qsTr("Memory controller"); value: F.pct(root.gpu.mem_busy) }
                Stat {
                    visible: root.nvidia
                    label: qsTr("PCIe ↓ · ↑")
                    value: qsTr("%1 · %2").arg(F.rate(root.gpu.pcie_rx_bps)).arg(F.rate(root.gpu.pcie_tx_bps))
                }
                Stat {
                    visible: root.amd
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
                note: root.nvidia ? qsTr("with decode as the line") : root.tegra ? qsTr("with video engines awake as the line") : root.intel ? qsTr("time awake, with video (your apps) as the line") : qsTr("with media engine as the line")
                value: F.pct(root.gpu.busy)
                valueColor: S.gpu
                Graph {
                    anchors.fill: parent
                    values: root.host ? root.host.gpuHistory : []
                    values2: root.nvidia ? (root.hist.dec || []) : (root.hist.media || [])
                    color: S.gpu
                    color2: S.vram
                    frameColor: S.frame
                    offset: root.offset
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
                    frameColor: S.frame
                    offset: root.offset
                }
            }
            Panel {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.preferredHeight: 190
                title: qsTr("Power")
                note: root.intel ? qsTr("needs root") : root.tegra ? qsTr("whole module, with the CPU · GPU · CV rail as the line")
                    : root.unified ? qsTr("whole chip, with graphics as the line") : qsTr("GPU board")
                value: root.hasPower ? F.watts(root.gpu.power_w) : "—"
                Graph {
                    anchors.fill: parent
                    visible: root.hasPower
                    values: root.host ? root.host.powerHistory : []
                    values2: root.unified ? (root.hist.gfxPower || []) : []
                    maximum: root.powerScale
                    color: S.text
                    color2: S.gpu
                    frameColor: S.frame
                    offset: root.offset
                }
                Text {
                    anchors.centerIn: parent
                    visible: !root.hasPower
                    width: parent.width - 40
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    text: root.gpu.cap_w ? qsTr("This card has no power sensor. Its limit is %1.").arg(F.watts(root.gpu.cap_w))
                                         : root.intel ? qsTr("Intel's power counter (RAPL) is readable only by root.")
                                         : qsTr("This GPU does not report its power.")
                    color: S.dim; font.pixelSize: 13
                }
            }
            // A Jetson or an Intel iGPU shows nothing about memory traffic
            // without root, so the fourth graph is temperature instead.
            Panel {
                visible: root.tegra || root.intel
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.preferredHeight: 190
                title: qsTr("Temperature")
                note: root.intel ? qsTr("CPU package; the GPU has no sensor of its own") : qsTr("GPU, with CPU as the line")
                value: F.temp(root.gpu.temp_c)
                Graph {
                    anchors.fill: parent
                    values: root.hist.gpuTemp || []
                    values2: root.intel ? [] : (root.hist.cpuTemp || [])
                    maximum: 105
                    color: S.temperature
                    color2: S.cpu
                    frameColor: S.frame
                    offset: root.offset
                }
            }
            Panel {
                visible: !root.tegra && !root.intel
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.preferredHeight: 190
                title: root.nvidia ? qsTr("Memory") : qsTr("Memory traffic")
                note: root.nvidia ? qsTr("controller load, with VRAM used as the line") : qsTr("reads, with writes as the line")
                value: root.nvidia ? F.pct(root.gpu.mem_busy)
                     : root.gpu.dram_read_mbs === undefined || root.gpu.dram_read_mbs === null ? "—"
                     : qsTr("R %1  W %2 GB/s").arg(F.num(root.gpu.dram_read_mbs / 1000, 1)).arg(F.num(root.gpu.dram_write_mbs / 1000, 1))
                Graph {
                    anchors.fill: parent
                    visible: root.nvidia
                    values: root.hist.memBusy || []
                    // VRAM used, as a percentage of the card's memory.
                    values2: (root.hist.vramUsed || []).map(function (g) { return root.mem.vram_total ? 100 * g * 1073741824 / root.mem.vram_total : NaN })
                    color: S.cpu
                    color2: S.vram
                    frameColor: S.frame
                    offset: root.offset
                }
                Graph {
                    anchors.fill: parent
                    visible: !root.nvidia
                    values: root.hist.dramRead || []
                    values2: root.hist.dramWrite || []
                    // Scaled to the busiest moment, with room above it.
                    maximum: Math.max(1000, Math.max.apply(null, (root.hist.dramRead || [0]).concat(root.hist.dramWrite || [0]).filter(function (v) { return !isNaN(v) })) * 1.2)
                    color: S.cpu
                    color2: S.warn
                    frameColor: S.frame
                    offset: root.offset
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
                note: root.amd ? qsTr("now, and the steps the driver can choose") : qsTr("now, and each one's maximum")
                ColumnLayout {
                    anchors.fill: parent
                    spacing: 7
                    Repeater {
                        model: root.gpu.clock_table || []
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 10
                            Text { text: qsTranslate("Clock", modelData.name); color: S.dim; font.pixelSize: 12; Layout.preferredWidth: 110 }
                            Text { text: F.mhz(modelData.mhz); color: S.text; font.pixelSize: 12; font.weight: Font.DemiBold; Layout.preferredWidth: 80; horizontalAlignment: Text.AlignRight }
                            Text { text: root.clockLevels(modelData); color: S.faint; font.pixelSize: 11; elide: Text.ElideRight; Layout.fillWidth: true }
                        }
                    }
                    Item { Layout.fillHeight: true }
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
                    Text {
                        visible: !(root.info.throttle_kinds || []).length
                        text: qsTr("This GPU doesn't report why it slows down.")
                        color: S.dim; font.pixelSize: 12
                    }
                    Repeater {
                        model: root.info.throttle_kinds || []
                        delegate: RowLayout {
                            required property var modelData
                            readonly property int seconds: root.throttleSeconds[modelData] || 0
                            readonly property bool now: (root.sample.throttling || []).indexOf(modelData) >= 0
                            Layout.fillWidth: true
                            spacing: 10
                            Rectangle { width: 8; height: 8; radius: 4; color: now ? S.warn : seconds ? Qt.darker(S.warn, 2) : S.track }
                            Text { text: qsTranslate("Throttle", modelData); color: now ? S.warn : S.dim; font.pixelSize: 12; Layout.preferredWidth: 140; elide: Text.ElideRight }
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
                    Item { Layout.fillHeight: true }
                }
            }

            // The NPU where there is one; otherwise what the card is.
            Panel {
                visible: root.hello.npu === true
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
            Panel {
                visible: root.hello.npu !== true
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.fillHeight: true
                title: qsTr("Device")
                note: root.info.name || ""
                ColumnLayout {
                    anchors.fill: parent
                    spacing: 7
                    Repeater {
                        model: root.info.details || []
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 10
                            Text { text: qsTranslate("Device", modelData[0]); color: S.dim; font.pixelSize: 12; Layout.preferredWidth: 120 }
                            Text { text: modelData[1]; color: S.text; font.pixelSize: 12; Layout.fillWidth: true; elide: Text.ElideRight }
                        }
                    }
                    Item { Layout.fillHeight: true }
                }
            }
        }

        Panel {
            Layout.fillWidth: true
            Layout.preferredHeight: 64 + Math.max(1, root.gpuProcs.length) * 26
            title: qsTr("GPU by process")
            note: root.nvidia ? qsTr("every process on the card") : root.tegra ? qsTr("needs root on a Jetson") : qsTr("your own processes; others need root to read")
            value: root.tegra || root.intel ? "" : root.unified ? qsTr("%1 GTT · %2 VRAM").arg(F.bytes(root.mem.gtt_used)).arg(F.bytes(root.mem.vram_used))
                                : qsTr("%1 of %2 VRAM").arg(F.bytes(root.mem.vram_used)).arg(F.bytes(root.mem.vram_total, 0))
            valueColor: S.gpu
            ColumnLayout {
                anchors.fill: parent
                spacing: 0
                RowLayout {
                    visible: !root.tegra
                    Layout.fillWidth: true
                    Layout.preferredHeight: 22
                    spacing: 8
                    Repeater {
                        model: root.splitColumns
                               ? [[qsTr("PID"), 80, "l"], [qsTr("Name"), -1, "l"], [qsTr("GTT"), 110, "r"], [qsTr("VRAM"), 110, "r"], [qsTr("Total"), 110, "r"], [qsTr("CPU"), 70, "r"]]
                               : [[qsTr("PID"), 80, "l"], [qsTr("Name"), -1, "l"], [qsTr("GPU"), 70, "r"], [root.intel ? qsTr("Memory") : qsTr("VRAM"), 110, "r"], [qsTr("CPU"), 70, "r"]]
                        delegate: Text {
                            required property var modelData
                            text: modelData[0]
                            color: S.dim; font.pixelSize: 11; font.weight: Font.DemiBold
                            Layout.preferredWidth: modelData[1]
                            Layout.fillWidth: modelData[1] < 0
                            horizontalAlignment: modelData[2] === "l" ? Text.AlignLeft : Text.AlignRight
                        }
                    }
                }
                Text {
                    visible: root.gpuProcs.length === 0
                    text: root.nvidia ? qsTr("No process is using the GPU.")
                        : root.tegra ? qsTr("Jetson's GPU driver (nvgpu) shows which processes use the GPU only to root, so halo can't list them.")
                        : qsTr("No process of yours holds GPU memory.")
                    wrapMode: Text.Wrap
                    Layout.fillWidth: true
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
                        Text { visible: root.splitColumns; text: F.bytes(modelData.gpu_gtt); color: S.gpu; font.pixelSize: 12; Layout.preferredWidth: 110; horizontalAlignment: Text.AlignRight }
                        Text { visible: !root.splitColumns; text: F.pct(modelData.gpu); color: modelData.gpu > 0 ? S.gpu : S.text; font.pixelSize: 12; Layout.preferredWidth: 70; horizontalAlignment: Text.AlignRight }
                        Text { text: F.bytes(root.intel ? modelData.gpu_mem : modelData.gpu_vram); color: S.vram; font.pixelSize: 12; Layout.preferredWidth: 110; horizontalAlignment: Text.AlignRight }
                        Text { visible: root.splitColumns; text: F.bytes(modelData.gpu_mem); color: S.text; font.pixelSize: 12; font.weight: Font.DemiBold; Layout.preferredWidth: 110; horizontalAlignment: Text.AlignRight }
                        Text { text: F.pct(modelData.cpu, 1); color: S.text; font.pixelSize: 12; Layout.preferredWidth: 70; horizontalAlignment: Text.AlignRight }
                    }
                }
            }
        }
    }
}

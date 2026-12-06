import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Auspex
import "Style.js" as S
import "Format.js" as F

// Every physical core, grouped by CCD, with the time split and rates that
// the overview leaves out.
Flickable {
    id: root
    property var host
    readonly property var cpu: host && host.sample.cpu ? host.sample.cpu : ({})
    readonly property var hello: host ? host.hello : ({})
    readonly property var hist: host ? host.histories : ({})
    readonly property var cores: hello.cores || []
    readonly property int columns: width > 1300 ? 4 : width > 900 ? 3 : 2

    function sum(list) {
        if (!list) return null
        var t = 0
        for (var i = 0; i < list.length; i++) t += list[i] || 0
        return t
    }
    function average(list) {
        if (!list || !list.length) return null
        return sum(list) / list.length
    }
    function ccdCores(ccd) { return cores.filter(function (c) { return c.ccd === ccd }) }
    function ccdStats(ccd) {
        var list = ccdCores(ccd), util = [], mhz = [], watts = 0
        for (var i = 0; i < list.length; i++) {
            for (var j = 0; j < list[i].threads.length; j++)
                util.push(cpu.threads ? cpu.threads[list[i].threads[j]] : 0)
            if (cpu.core_mhz) mhz.push(cpu.core_mhz[list[i].id])
            if (cpu.core_w) watts += cpu.core_w[list[i].id] || 0
        }
        return { util: average(util), mhz: average(mhz), watts: cpu.core_w ? watts : null, threads: util.length, cores: list.length }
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

        // TMOG's Performance › CPU block: an LED bar, then a framed graph
        // per logical processor, then the numbers and the specs.
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: cpuBlock.implicitHeight + 32
            color: theme.panel
            border.color: theme.border
            radius: theme.radius

            ColumnLayout {
                id: cpuBlock
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 16 }
                spacing: 8

                RowLayout {
                    Layout.fillWidth: true
                    PlainText { text: qsTr("CPU"); color: theme.text; font.pixelSize: 26; font.weight: Font.Bold }
                    Item { Layout.fillWidth: true }
                    PlainText { text: root.hello.cpu_model || ""; color: theme.dim; font.pixelSize: 13 }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 14
                    LedBar {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 24
                        segments: Math.max(10, Math.floor(width / 16))
                        gap: 3
                        value: (root.cpu.util || 0) / 100
                    }
                    PlainText {
                        text: F.pct(root.cpu.util, 1)
                        color: theme.cpu; font.pixelSize: 22; font.weight: Font.DemiBold
                        Layout.preferredWidth: 80
                        horizontalAlignment: Text.AlignRight
                    }
                }
                PlainText { text: qsTr("%1 logical processors").arg(root.hello.threads || 0); color: theme.dim; font.pixelSize: 13 }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 6
                    PlainText { text: qsTr("% Utilization by logical processor"); color: theme.dim; font.pixelSize: 13 }
                    Item { Layout.fillWidth: true }
                    Row {
                        spacing: 14
                        Repeater {
                            model: [[qsTr("Utilization"), theme.cpu], [qsTr("Kernel"), theme.kernel]]
                            delegate: Row {
                                required property var modelData
                                spacing: 5
                                Rectangle { width: 12; height: 2; color: modelData[1]; anchors.verticalCenter: parent.verticalCenter }
                                PlainText { text: modelData[0]; color: theme.dim; font.pixelSize: 11 }
                            }
                        }
                    }
                }
                GridLayout {
                    Layout.fillWidth: true
                    columns: root.width > 1100 ? 8 : 4
                    columnSpacing: 6
                    rowSpacing: 6
                    Repeater {
                        model: root.hello.threads || 0
                        delegate: ThreadGraph {
                            required property int index
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            Layout.preferredHeight: 74
                            label: qsTr("CPU %1").arg(index)
                            values: root.host && root.host.threadHistory[index] ? root.host.threadHistory[index] : []
                            kernel: root.host && root.host.threadKernelHistory[index] ? root.host.threadKernelHistory[index] : []
                            offset: root.host ? root.host.sampleCount : 0
                            util: root.cpu.threads ? root.cpu.threads[index] : null
                        }
                    }
                }

                // The numbers under the grid, as in TMOG.
                GridLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 10
                    columns: 5
                    columnSpacing: 30
                    rowSpacing: 12
                    Stat { label: qsTr("Utilization"); value: F.pct(root.cpu.util, 1) }
                    Stat { label: qsTr("Speed"); value: F.mhz(root.average(root.cpu.core_mhz || root.cpu.thread_mhz)) }
                    Stat { label: qsTr("Processes"); value: root.host && root.host.sample.process_count ? F.num(root.host.sample.process_count) : "—" }
                    Stat { label: qsTr("Threads"); value: root.cpu.tasks ? F.num(root.cpu.tasks) : "—" }
                    Stat { label: qsTr("Up time"); value: F.clock(root.host ? root.host.sample.uptime : null) }
                    Stat { label: qsTr("Kernel time"); value: root.cpu.split ? F.pct(root.cpu.split.system + root.cpu.split.irq, 1) : "—"; color: theme.kernel }
                    Stat { label: qsTr("I/O wait"); value: root.cpu.split ? F.pct(root.cpu.split.iowait, 1) : "—" }
                    Stat { label: qsTr("Temperature"); value: F.temp(root.cpu.temp_c); color: root.cpu.temp_c > 90 ? theme.bad : theme.temperature }
                    Stat { label: qsTr("Core power"); value: F.watts(root.sum(root.cpu.core_w)) }
                    Stat { label: qsTr("Load average"); value: root.cpu.load ? root.cpu.load.map(function (v) { return F.num(v, 2) }).join("  ") : "—" }
                    Stat { label: qsTr("Context switches"); value: root.cpu.ctxt_s === undefined ? "—" : qsTr("%1/s").arg(F.num(root.cpu.ctxt_s)) }
                    Stat { label: qsTr("Interrupts"); value: root.cpu.intr_s === undefined ? "—" : qsTr("%1/s").arg(F.num(root.cpu.intr_s)) }
                    Stat { label: qsTr("Waiting on I/O"); value: root.cpu.blocked === undefined ? "—" : "" + root.cpu.blocked }
                }

                GridLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 10
                    columns: 4
                    columnSpacing: 16
                    rowSpacing: 5
                    Repeater {
                        model: [
                            [qsTr("Maximum speed"), F.mhz(root.hello.cpu_max_mhz)],
                            [qsTr("Sockets"), "1"],
                            [qsTr("Minimum speed"), F.mhz(root.hello.cpu_min_mhz)],
                            [qsTr("Physical cores"), "" + root.cores.length],
                            [qsTr("L3 cache"), root.hello.l3 && root.hello.ccds ? qsTr("%1 × %2").arg(root.hello.ccds.length).arg(root.hello.l3.replace("K", "") >= 1024 ? (root.hello.l3.replace("K", "") / 1024) + " MB" : root.hello.l3) : "—"],
                            [qsTr("Logical processors"), "" + (root.hello.threads || "—")],
                            [qsTr("Virtualization"), root.hello.virtualization ? qsTr("Supported") : qsTr("Not available")],
                            [root.hello.cpu_group === "Cluster" ? qsTr("Clusters") : root.hello.cpu_group === "CCD" ? qsTr("CCDs") : qsTr("L3 groups"), root.hello.ccds ? "" + root.hello.ccds.length : "—"],
                            [qsTr("Frequency driver"), root.hello.cpu_driver || "—"],
                            [qsTr("Governor"), root.hello.cpu_governor || "—"],
                            [qsTr("Energy preference"), root.hello.cpu_epp || "—"],
                            [qsTr("Kernel"), root.hello.kernel || "—"]
                        ]
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.columnSpan: 2
                            spacing: 16
                            PlainText { text: modelData[0]; color: theme.dim; font.pixelSize: 12; Layout.preferredWidth: 140 }
                            PlainText { text: modelData[1]; color: theme.text; font.pixelSize: 12; Layout.fillWidth: true; elide: Text.ElideRight }
                        }
                    }
                }
            }
        }

        // History graphs.
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 190
            spacing: 12
            Panel {
                Layout.fillWidth: true
                Layout.fillHeight: true
                title: qsTr("Utilization")
                note: qsTr("with kernel time and temperature")
                value: F.pct(root.cpu.util)
                valueColor: theme.cpu
                Graph {
                    gridColor: theme.grid
                    anchors.fill: parent
                    values: root.host ? root.host.cpuHistory : []
                    values2: root.hist.cpuKernel || []
                    values3: root.hist.cpuTemp || []
                    maximum3: 110
                    color: theme.cpu
                    color2: theme.kernel
                    color3: theme.temperature
                    frameColor: theme.frame
                    offset: root.host ? root.host.sampleCount : 0
                }
            }
            Panel {
                Layout.fillWidth: true
                Layout.fillHeight: true
                title: qsTr("Core power")
                note: qsTr("all %1 cores, last 2 min").arg(root.cores.length)
                value: F.watts(root.sum(root.cpu.core_w))
                PlainText {
                    anchors.centerIn: parent
                    visible: !root.cpu.core_w
                    width: parent.width - 40
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    text: qsTr("This CPU doesn't report power per core.")
                    color: theme.dim; font.pixelSize: 13
                }
                Graph {
                    gridColor: theme.grid
                    anchors.fill: parent
                    visible: !!root.cpu.core_w
                    values: root.hist.coresPower || []
                    maximum: 140
                    color: theme.gpu
                    frameColor: theme.frame
                    offset: root.host ? root.host.sampleCount : 0
                }
            }
            Panel {
                Layout.fillWidth: true
                Layout.fillHeight: true
                title: qsTr("Temperature")
                note: root.hello.cpu_group === "CCD" ? qsTr("Tctl, last 2 min") : qsTr("last 2 min")
                value: F.temp(root.cpu.temp_c)
                valueColor: root.cpu.temp_c > 90 ? theme.bad : theme.text
                Graph {
                    gridColor: theme.grid
                    anchors.fill: parent
                    values: root.hist.cpuTemp || []
                    maximum: 105
                    color: theme.temperature
                    frameColor: theme.frame
                    offset: root.host ? root.host.sampleCount : 0
                }
            }
        }

        // One section per CCD.
        Repeater {
            model: root.hello.ccds ? root.hello.ccds.length : 0
            delegate: ColumnLayout {
                id: ccdSection
                required property int index
                readonly property var stats: root.ccdStats(index)
                Layout.fillWidth: true
                spacing: 8

                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 6
                    spacing: 14
                    PlainText { text: root.hello.cpu_group === "CCD" ? qsTr("CCD %1").arg(ccdSection.index) : root.hello.cpu_group_names && root.hello.cpu_group_names[ccdSection.index] ? qsTr("%1 cores").arg(root.hello.cpu_group_names[ccdSection.index]) : root.hello.cpu_group === "Cluster" ? qsTr("Cluster %1").arg(ccdSection.index) : qsTr("Cores"); color: theme.text; font.pixelSize: 16; font.weight: Font.DemiBold }
                    PlainText {
                        text: qsTr("%1 cores · %2 threads · one shared L3 cache").arg(ccdSection.stats.cores).arg(ccdSection.stats.threads)
                        color: theme.dim; font.pixelSize: 12
                    }
                    Item { Layout.fillWidth: true }
                    PlainText { text: qsTr("%1 busy").arg(F.pct(ccdSection.stats.util)); color: theme.cpu; font.pixelSize: 13; font.weight: Font.DemiBold }
                    PlainText { text: F.mhz(ccdSection.stats.mhz); color: theme.text; font.pixelSize: 13 }
                    PlainText { text: F.watts(ccdSection.stats.watts); color: theme.text; font.pixelSize: 13 }
                }

                GridLayout {
                    Layout.fillWidth: true
                    columns: root.columns
                    columnSpacing: 10
                    rowSpacing: 10
                    Repeater {
                        model: root.ccdCores(ccdSection.index)
                        delegate: CoreCard {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            core: modelData
                            cpu: root.cpu
                            threadHistory: root.host ? root.host.threadHistory : []
                            kernelHistory: root.host ? root.host.threadKernelHistory : []
                            offset: root.host ? root.host.sampleCount : 0
                        }
                    }
                }
            }
        }
    }
}

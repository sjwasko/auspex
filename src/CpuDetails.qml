import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Halo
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

        // Headline numbers.
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 70
            color: S.panel
            border.color: S.border
            radius: theme.radius
            Flow {
                anchors { fill: parent; margins: 14 }
                spacing: 34
                Stat { label: qsTr("Utilization"); value: F.pct(root.cpu.util); color: S.cpu }
                Stat { label: qsTr("Average clock"); value: F.mhz(root.average(root.cpu.core_mhz || root.cpu.thread_mhz)) }
                Stat { label: qsTr("Temperature"); value: F.temp(root.cpu.temp_c); color: root.cpu.temp_c > 90 ? S.bad : S.text }
                Stat { label: qsTr("Core power"); value: F.watts(root.sum(root.cpu.core_w)) }
                Stat {
                    label: qsTr("User · system · I/O wait")
                    value: root.cpu.split ? qsTr("%1 · %2 · %3").arg(F.pct(root.cpu.split.user)).arg(F.pct(root.cpu.split.system)).arg(F.pct(root.cpu.split.iowait)) : "—"
                }
                Stat { label: qsTr("Context switches"); value: root.cpu.ctxt_s === undefined ? "—" : qsTr("%1/s").arg(F.num(root.cpu.ctxt_s)) }
                Stat { label: qsTr("Interrupts"); value: root.cpu.intr_s === undefined ? "—" : qsTr("%1/s").arg(F.num(root.cpu.intr_s)) }
                Stat { label: qsTr("Load average"); value: root.cpu.load ? root.cpu.load.map(function (v) { return F.num(v, 2) }).join("  ") : "—" }
                Stat { label: qsTr("Waiting on I/O"); value: root.cpu.blocked === undefined ? "—" : "" + root.cpu.blocked }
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
                note: qsTr("total, with system time as the line")
                value: F.pct(root.cpu.util)
                valueColor: S.cpu
                Graph {
                    anchors.fill: parent
                    values: root.host ? root.host.cpuHistory : []
                    values2: root.hist.cpuSystem || []
                    color: S.cpu
                    color2: S.warn
                }
            }
            Panel {
                Layout.fillWidth: true
                Layout.fillHeight: true
                title: qsTr("Core power")
                note: qsTr("all 16 cores, last 2 min")
                value: F.watts(root.sum(root.cpu.core_w))
                Graph {
                    anchors.fill: parent
                    values: root.hist.coresPower || []
                    maximum: 140
                    color: S.gpu
                }
            }
            Panel {
                Layout.fillWidth: true
                Layout.fillHeight: true
                title: qsTr("Temperature")
                note: qsTr("Tctl, last 2 min")
                value: F.temp(root.cpu.temp_c)
                valueColor: root.cpu.temp_c > 90 ? S.bad : S.text
                Graph {
                    anchors.fill: parent
                    values: root.hist.cpuTemp || []
                    maximum: 105
                    color: S.bad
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
                    Text { text: qsTr("CCD %1").arg(ccdSection.index); color: S.text; font.pixelSize: 16; font.weight: Font.DemiBold }
                    Text {
                        text: qsTr("%1 cores · %2 threads · one shared L3 cache").arg(ccdSection.stats.cores).arg(ccdSection.stats.threads)
                        color: S.dim; font.pixelSize: 12
                    }
                    Item { Layout.fillWidth: true }
                    Text { text: qsTr("%1 busy").arg(F.pct(ccdSection.stats.util)); color: S.cpu; font.pixelSize: 13; font.weight: Font.DemiBold }
                    Text { text: F.mhz(ccdSection.stats.mhz); color: S.text; font.pixelSize: 13 }
                    Text { text: F.watts(ccdSection.stats.watts); color: S.text; font.pixelSize: 13 }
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
                        }
                    }
                }
            }
        }
    }
}

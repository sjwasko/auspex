import QtQuick
import QtQuick.Layouts
import Auspex
import "Style.js" as S
import "Format.js" as F

// The overview's CPU card, laid out like TMOG's summary: four vertical LED
// meters beside a "CPU Overview" graph of utilization, kernel time and
// temperature, with a bar per thread grouped by CCD underneath.
Panel {
    id: root
    property var host
    readonly property var cpu: host && host.sample.cpu ? host.sample.cpu : ({})
    readonly property var gpu: host && host.sample.gpu ? host.sample.gpu : ({})
    readonly property var hello: host ? host.hello : ({})
    readonly property var hist: host ? host.histories : ({})
    readonly property var ccds: hello.ccds || []
    readonly property real avgMhz: {
        var list = cpu.core_mhz || cpu.thread_mhz || []
        var t = 0, n = 0
        for (var i = 0; i < list.length; i++) if (list[i]) { t += list[i]; n++ }
        return n ? t / n : 0
    }

    title: qsTr("CPU")
    note: hello.threads ? qsTr("%1 threads · up to %2").arg(hello.threads).arg(F.mhz(hello.cpu_max_mhz)) : ""
    value: F.pct(cpu.util)
    valueColor: theme.cpu

    ColumnLayout {
        anchors.fill: parent
        spacing: 10

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 14

            // CPU, clock, temperature and power as LED columns.
            Repeater {
                model: [
                    { label: qsTr("CPU"), color: theme.cpu, fraction: (root.cpu.util || 0) / 100, text: F.pct(root.cpu.util) },
                    { label: qsTr("Clock"), color: theme.text, fraction: root.hello.cpu_max_mhz ? root.avgMhz / root.hello.cpu_max_mhz : 0, text: F.mhz(root.avgMhz || null) },
                    { label: qsTr("Temp"), color: theme.temperature, fraction: (root.cpu.temp_c || 0) / 105, text: F.temp(root.cpu.temp_c) },
                    { label: qsTr("Power"), color: theme.gpu, fraction: (root.gpu.cores_w || 0) / 120, text: F.watts(root.gpu.cores_w) }
                ]
                delegate: ColumnLayout {
                    required property var modelData
                    Layout.fillHeight: true
                    Layout.preferredWidth: 40
                    spacing: 5
                    PlainText { text: modelData.label; color: modelData.color; font.pixelSize: 11; font.weight: Font.DemiBold; Layout.alignment: Qt.AlignHCenter }
                    LedBar {
                        Layout.fillHeight: true
                        Layout.preferredWidth: 22
                        Layout.alignment: Qt.AlignHCenter
                        vertical: true
                        segments: Math.max(8, Math.floor(height / 6))
                        gap: 2
                        value: modelData.fraction
                    }
                    PlainText { text: modelData.text; color: theme.text; font.pixelSize: 10; Layout.alignment: Qt.AlignHCenter }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 4
                // The legend is clipped rather than allowed to widen the
                // card, which would push the newest data out of sight.
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: legend.implicitHeight
                    clip: true
                    Row {
                        id: legend
                        x: 36
                        spacing: 14
                        Repeater {
                            model: [[qsTr("Utilization"), theme.cpu], [qsTr("Kernel"), theme.kernel], [qsTr("Temperature"), theme.temperature]]
                            delegate: Row {
                                required property var modelData
                                spacing: 5
                                Rectangle { width: 12; height: 2; color: modelData[1]; anchors.verticalCenter: parent.verticalCenter }
                                PlainText { text: modelData[0]; color: theme.dim; font.pixelSize: 11 }
                            }
                        }
                    }
                }
                // Percent on the left, degrees on the right, as in TMOG.
                RowLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 6
                    Item {
                        Layout.preferredWidth: 30
                        Layout.fillHeight: true
                        Repeater {
                            model: ["100%", "50%", "0%"]
                            delegate: PlainText {
                                required property var modelData
                                required property int index
                                y: index * (parent.height - height) / 2
                                anchors.right: parent.right
                                text: modelData; color: theme.faint; font.pixelSize: 9
                            }
                        }
                    }
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        color: theme.graphBack
                        border.color: theme.frame
                        radius: Math.min(3, theme.radius)
                        Graph {
                            gridColor: theme.grid
                            anchors { fill: parent; margins: 1 }
                            values: root.host ? root.host.cpuHistory : []
                            values2: root.hist.cpuKernel || []
                            values3: root.hist.cpuTemp || []
                            maximum3: 110
                            color: theme.cpu
                            color2: theme.kernel
                            color3: theme.temperature
                            offset: root.host ? root.host.sampleCount : 0
                        }
                    }
                    Item {
                        Layout.preferredWidth: 30
                        Layout.fillHeight: true
                        Repeater {
                            model: ["110°", "55°", "0°"]
                            delegate: PlainText {
                                required property var modelData
                                required property int index
                                y: index * (parent.height - height) / 2
                                text: modelData; color: theme.temperature; opacity: theme.dark ? 0.7 : 1; font.pixelSize: 9
                            }
                        }
                    }
                }
            }
        }

        // One row per CCD (CPUs sharing an L3 cache), one bar per thread.
        Repeater {
            model: root.ccds
            delegate: RowLayout {
                required property var modelData
                required property int index
                Layout.fillWidth: true
                spacing: 10
                ColumnLayout {
                    spacing: 0
                    Layout.preferredWidth: 72
                    PlainText { text: root.hello.cpu_group === "CCD" ? qsTr("CCD %1").arg(index) : root.hello.cpu_group_names && root.hello.cpu_group_names[index] ? qsTr("%1 cores").arg(root.hello.cpu_group_names[index]) : root.hello.cpu_group === "Cluster" ? qsTr("Cluster %1").arg(index) : qsTr("Cores"); color: theme.dim; font.pixelSize: 11 }
                    PlainText {
                        text: F.mhz(root.cpu.ccd_mhz ? root.cpu.ccd_mhz[index] : null)
                        color: theme.text; font.pixelSize: 12; font.weight: Font.DemiBold
                    }
                }
                // Each thread is a short LED column, sized from this fixed
                // box so the bars can never push the panel wider.
                Item {
                    id: bars
                    Layout.fillWidth: true
                    Layout.preferredHeight: 28
                    readonly property int count: modelData.length
                    Row {
                        spacing: 3
                        Repeater {
                            model: modelData
                            delegate: LedBar {
                                required property var modelData
                                width: Math.max(3, (bars.width - 3 * (bars.count - 1)) / bars.count)
                                height: bars.height
                                vertical: true
                                segments: 7
                                gap: 1
                                value: root.cpu.threads ? (root.cpu.threads[modelData] || 0) / 100 : 0
                            }
                        }
                    }
                }
            }
        }
    }
}

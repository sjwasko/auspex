import QtQuick
import QtQuick.Layouts
import Halo
import "Style.js" as S
import "Format.js" as F

Panel {
    id: root
    property var host
    readonly property var cpu: host && host.sample.cpu ? host.sample.cpu : ({})
    readonly property var gpu: host && host.sample.gpu ? host.sample.gpu : ({})
    readonly property var hello: host ? host.hello : ({})
    readonly property var ccds: hello.ccds || []

    title: qsTr("CPU")
    note: hello.threads ? qsTr("%1 threads · up to %2").arg(hello.threads).arg(F.mhz(hello.cpu_max_mhz)) : ""
    value: F.pct(cpu.util)
    valueColor: S.cpu

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        Graph {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 80
            values: root.host ? root.host.cpuHistory : []
            color: S.cpu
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
                    Text { text: qsTr("CCD %1").arg(index); color: S.dim; font.pixelSize: 11 }
                    Text {
                        text: F.mhz(root.cpu.ccd_mhz ? root.cpu.ccd_mhz[index] : null)
                        color: S.text; font.pixelSize: 12; font.weight: Font.DemiBold
                    }
                }
                // Bars size from this fixed-width box, not from the Row they
                // sit in, so they can never push the panel wider.
                Item {
                    id: bars
                    Layout.fillWidth: true
                    Layout.preferredHeight: 30
                    readonly property int count: modelData.length
                    Row {
                    spacing: 3
                    Repeater {
                        model: modelData
                        delegate: Rectangle {
                            required property var modelData
                            readonly property var util: root.cpu.threads ? root.cpu.threads[modelData] : null
                            width: Math.max(3, (bars.width - 3 * (bars.count - 1)) / bars.count)
                            height: 30
                            radius: Math.min(2, theme.radius)
                            color: S.track
                            Rectangle {
                                anchors.bottom: parent.bottom
                                width: parent.width
                                height: parent.height * Math.max(0.04, (parent.util || 0) / 100)
                                radius: parent.radius
                                color: S.heat(parent.util)
                                Behavior on height { NumberAnimation { duration: 250 } }
                            }
                        }
                    }
                    }
                }
            }
        }

        Flow {
            Layout.fillWidth: true
            spacing: 24
            Stat { label: qsTr("Temperature"); value: F.temp(root.cpu.temp_c); color: root.cpu.temp_c > 90 ? S.bad : S.text }
            Stat { label: qsTr("Core power"); value: F.watts(root.gpu.cores_w) }
            Stat {
                label: qsTr("Load average")
                value: root.cpu.load ? root.cpu.load.map(function (v) { return F.num(v, 2) }).join("  ") : "—"
            }
            Stat { label: qsTr("Running / tasks"); value: root.cpu.tasks ? root.cpu.running + " / " + root.cpu.tasks : "—" }
        }
    }
}

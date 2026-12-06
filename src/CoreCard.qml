import QtQuick
import QtQuick.Layouts
import Auspex
import "Style.js" as S
import "Format.js" as F

// One physical core: its clock and power from the SMU, and a small graph
// for each of its two SMT threads.
Rectangle {
    id: card
    property var core          // {id, threads: [a, b], ccd}
    property var cpu           // sample.cpu
    property var threadHistory // host.threadHistory
    property var kernelHistory // host.threadKernelHistory
    property int offset: 0

    readonly property var mhz: cpu.core_mhz ? cpu.core_mhz[core.id] : (cpu.thread_mhz ? cpu.thread_mhz[core.threads[0]] : null)
    readonly property var watts: cpu.core_w ? cpu.core_w[core.id] : null
    readonly property var active: cpu.core_c0 ? cpu.core_c0[core.id] : null

    color: theme.panelRaised
    border.color: theme.border
    radius: Math.min(6, theme.radius)
    implicitHeight: 128

    ColumnLayout {
        anchors { fill: parent; margins: 10 }
        spacing: 6

        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            PlainText { text: qsTr("Core %1").arg(card.core.id); color: theme.text; font.pixelSize: 12; font.weight: Font.DemiBold }
            Item { Layout.fillWidth: true }
            PlainText { text: F.mhz(card.mhz); color: theme.cpu; font.pixelSize: 12; font.weight: Font.DemiBold }
        }

        Repeater {
            model: card.core.threads
            delegate: RowLayout {
                required property var modelData
                readonly property var util: card.cpu.threads ? card.cpu.threads[modelData] : null
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 6
                PlainText { text: "T" + modelData; color: theme.faint; font.pixelSize: 10; Layout.preferredWidth: 22 }
                Graph {
                    gridColor: theme.grid
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    capacity: 60
                    gridColumns: 6
                    offset: card.offset
                    frameColor: theme.frame
                    values: card.threadHistory && card.threadHistory[modelData] ? card.threadHistory[modelData] : []
                    values2: card.kernelHistory && card.kernelHistory[modelData] ? card.kernelHistory[modelData] : []
                    color: theme.cpu
                    color2: theme.kernel
                }
                PlainText {
                    text: F.pct(util)
                    color: theme.text; font.pixelSize: 11
                    horizontalAlignment: Text.AlignRight
                    Layout.preferredWidth: 34
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            PlainText { text: F.watts(card.watts); color: theme.dim; font.pixelSize: 11; Layout.preferredWidth: 46 }
            // C0 is the share of time the core was awake and executing.
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 4
                radius: Math.min(2, theme.radius)
                color: theme.track
                Rectangle {
                    width: parent.width * Math.min(1, (card.active || 0) / 100)
                    height: parent.height; radius: Math.min(2, theme.radius); color: theme.cpu
                }
            }
            PlainText { text: card.active === null || card.active === undefined ? "" : qsTr("C0 %1").arg(F.pct(card.active)); color: theme.faint; font.pixelSize: 10 }
        }
    }
}

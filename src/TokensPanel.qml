import QtQuick
import QtQuick.Layouts
import Auspex
import "Format.js" as F

// How fast the host's model servers read prompts and write replies. Reading
// runs far faster than writing, so each has its own graph and scale.
Panel {
    id: root
    property var host
    readonly property var llm: host && host.sample.llm ? host.sample.llm : null
    readonly property var hist: host ? host.histories : ({})

    function peak(list) {
        var m = 10
        for (var i = 0; i < (list || []).length; i++) if (list[i] > m) m = list[i]
        return m * 1.15
    }

    visible: llm !== null
    title: qsTr("Tokens per second")
    note: !llm ? "" : [llm.model, llm.servers > 1 ? qsTr("%1 servers").arg(llm.servers) : "",
                       llm.read_tps || llm.write_tps ? "" : qsTr("idle")].filter(function (s) { return s }).join(" · ")

    RowLayout {
        anchors.fill: parent
        spacing: 24
        Repeater {
            model: [{ label: qsTr("Read · prompt"), key: "read_tps", series: "readTps" },
                    { label: qsTr("Write · reply"), key: "write_tps", series: "writeTps" }]
            delegate: RowLayout {
                id: side
                required property var modelData
                required property int index
                readonly property color tone: index ? theme.gpu : theme.cpu
                readonly property var speed: root.llm ? root.llm[modelData.key] : null
                readonly property var values: root.hist[modelData.series] || []
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 1
                spacing: 14
                ColumnLayout {
                    Layout.preferredWidth: 116
                    Layout.maximumWidth: 116
                    spacing: 0
                    PlainText { text: side.modelData.label; color: theme.dim; font.pixelSize: 12 }
                    PlainText {
                        text: F.tps(side.speed)
                        color: side.speed > 0 ? side.tone : theme.dim
                        font.pixelSize: 32; font.weight: Font.Bold
                    }
                }
                Graph {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    gridColor: theme.grid
                    values: side.values
                    maximum: root.peak(side.values)
                    color: side.tone
                    offset: root.host ? root.host.sampleCount : 0
                }
            }
        }
    }
}

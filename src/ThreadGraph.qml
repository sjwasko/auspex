import QtQuick
import Auspex
import "Style.js" as S
import "Format.js" as F

// One logical processor, framed like a cell of TMOG's "% Utilization by
// logical processor" grid: utilization in blue, kernel time in red.
Rectangle {
    id: box
    property string label
    property var values: []
    property var kernel: []
    property int offset: 0
    property var util: null

    color: S.graphBack
    radius: Math.min(3, theme.radius)
    border.color: S.frame

    Graph {
        anchors { fill: parent; margins: 1 }
        values: box.values
        values2: box.kernel
        color: S.cpu
        color2: S.kernel
        capacity: 60
        gridColumns: 6
        offset: box.offset
    }
    PlainText {
        anchors { left: parent.left; top: parent.top; margins: 5 }
        text: box.label
        color: S.dim; font.pixelSize: 10; font.weight: Font.DemiBold
    }
    PlainText {
        anchors { right: parent.right; top: parent.top; margins: 5 }
        text: F.pct(box.util)
        color: box.util > 85 ? S.bad : S.text
        font.pixelSize: 10
    }
}

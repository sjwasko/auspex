import QtQuick
import QtQuick.Layouts
import Auspex
import "Style.js" as S
import "Format.js" as F

// One history graph. Hovering reads the value under the pointer (shared
// across every graph on the page); dragging across it zooms all of them
// into that span, and a double-click zooms back out.
Panel {
    id: root
    property var view            // the HistoryView, for shared hover and zoom
    property var values: []
    property var values2: []
    property real maximum: 100
    property color color: theme.gpu
    property color color2: theme.text
    property var format: function (v) { return F.num(v) }
    property string line2Label

    readonly property int count: values.length
    readonly property int hoverIndex: view ? view.hoverIndex : -1
    readonly property real hoverValue: hoverIndex >= 0 && hoverIndex < count ? values[hoverIndex] : NaN

    value: hoverIndex >= 0 ? format(hoverValue) : ""
    valueColor: color

    Rectangle {
        anchors.fill: parent
        color: theme.graphBack
        border.color: theme.frame
        radius: Math.min(3, theme.radius)

        Graph {
            gridColor: theme.grid
            id: graph
            anchors { fill: parent; margins: 1 }
            values: root.values
            values2: root.values2
            maximum: root.maximum
            capacity: Math.max(2, root.count)
            color: root.color
            color2: root.color2
            gridColumns: 12
        }

        // The selection while dragging.
        Rectangle {
            visible: area.dragging
            x: Math.min(area.startX, area.currentX)
            width: Math.abs(area.currentX - area.startX)
            height: parent.height
            color: theme.selected
            border.color: theme.accent
        }
        // Where the pointer is, on every graph at once.
        Rectangle {
            visible: root.hoverIndex >= 0 && root.count > 1
            x: root.count > 1 ? root.hoverIndex / (root.count - 1) * (parent.width - 2) : 0
            width: 1
            height: parent.height
            color: S.tint(theme.text, 0.45)
        }
        PlainText {
            visible: root.hoverIndex >= 0 && root.line2Label !== "" && root.values2.length > root.hoverIndex
            anchors { left: parent.left; top: parent.top; margins: 6 }
            text: visible ? qsTr("%1 %2").arg(root.line2Label).arg(root.format(root.values2[root.hoverIndex])) : ""
            color: root.color2
            font.pixelSize: 11
        }

        MouseArea {
            id: area
            anchors.fill: parent
            hoverEnabled: true
            preventStealing: true
            property real startX: 0
            property real currentX: 0
            property bool dragging: false
            function indexAt(x) { return Math.max(0, Math.min(root.count - 1, Math.round(x / width * (root.count - 1)))) }
            onPositionChanged: function (mouse) {
                if (root.view) root.view.hoverIndex = indexAt(mouse.x)
                if (pressed) { currentX = Math.max(0, Math.min(width, mouse.x)); dragging = Math.abs(currentX - startX) > 6 }
            }
            onExited: if (root.view && !pressed) root.view.hoverIndex = -1
            onPressed: function (mouse) { startX = mouse.x; currentX = mouse.x; dragging = false }
            onReleased: {
                if (dragging && root.view)
                    root.view.zoomTo(indexAt(Math.min(startX, currentX)), indexAt(Math.max(startX, currentX)))
                dragging = false
            }
            onDoubleClicked: if (root.view) root.view.zoomOut()
        }
    }
}

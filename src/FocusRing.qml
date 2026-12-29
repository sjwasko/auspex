import QtQuick
import "Style.js" as S

// shadcn/ui's focus ring: a solid edge with a soft 3 px halo around it. Only
// keyboard focus shows it. inset draws it inside, for rows a list would clip.
Rectangle {
    property bool shown: false
    property bool inset: false
    property color tone: theme.ring
    property real corner: theme.radiusMd
    visible: shown
    anchors.fill: parent
    color: "transparent"
    radius: corner
    border.color: tone
    border.width: inset ? 2 : 1
    Rectangle {
        visible: !parent.inset
        anchors { fill: parent; margins: -3 }
        color: "transparent"
        radius: parent.corner + 3
        border.width: 3
        border.color: S.tint(parent.tone, 0.5)
    }
}

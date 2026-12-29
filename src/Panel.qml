import QtQuick
import QtQuick.Layouts
import "Style.js" as S

// A titled card. The headline value sits at the top right, like TMOG. A
// drillable card opens a detail page: the whole card is the target, its
// border takes the accent on hover, and a small Details pill says so.
Rectangle {
    id: panel
    property string title
    property string value
    property color valueColor: theme.text
    property string note
    property bool drillable: false
    signal opened()
    default property alias content: body.data

    color: theme.panel
    border.color: panel.drillable && drillHover.hovered ? S.tint(theme.accent, 0.7) : theme.border
    radius: theme.radius

    PlainText {
        id: titleText
        anchors { left: parent.left; top: parent.top; leftMargin: 16; topMargin: 13 }
        text: panel.title
        color: theme.text
        font.pixelSize: 13
        font.weight: Font.DemiBold
    }
    PlainText {
        anchors { left: titleText.right; baseline: titleText.baseline; leftMargin: 8; right: details.visible ? details.left : valueText.left; rightMargin: 8 }
        text: panel.note
        color: theme.dim
        font.pixelSize: 11
        elide: Text.ElideRight
    }
    Badge {
        id: details
        visible: panel.drillable
        anchors { right: valueText.left; verticalCenter: titleText.verticalCenter; rightMargin: 10 }
        implicitHeight: 20
        fontSize: 10
        strong: true
        text: qsTr("Details ›")
        tone: drillHover.hovered ? theme.accentText : "transparent"
    }
    PlainText {
        id: valueText
        anchors { right: parent.right; baseline: titleText.baseline; rightMargin: 16 }
        text: panel.value
        color: panel.valueColor
        font.pixelSize: 18
        font.weight: Font.DemiBold
    }
    HoverHandler { id: drillHover; enabled: panel.drillable; cursorShape: Qt.PointingHandCursor }
    TapHandler { enabled: panel.drillable; onTapped: panel.opened() }
    Pressable {
        visible: panel.drillable
        label: qsTr("%1 details").arg(panel.title)
        corner: panel.radius
        onActivated: panel.opened()
    }

    Item {
        id: body
        clip: true
        anchors { fill: parent; topMargin: 40; leftMargin: 16; rightMargin: 16; bottomMargin: 13 }
    }
}

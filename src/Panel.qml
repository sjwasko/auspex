import QtQuick
import QtQuick.Layouts
import "Style.js" as S

// A titled card. The headline value sits at the top right, like TMOG.
Rectangle {
    id: panel
    property string title
    property string value
    property color valueColor: S.text
    property string note
    // Set to make the whole card open a detail page.
    property bool drillable: false
    signal opened()
    default property alias content: body.data

    color: S.panel
    border.color: S.border
    radius: theme.radius

    PlainText {
        id: titleText
        anchors { left: parent.left; top: parent.top; leftMargin: 14; topMargin: 11 }
        text: panel.title
        color: S.text
        font.pixelSize: 13
        font.weight: Font.DemiBold
    }
    PlainText {
        anchors { left: titleText.right; baseline: titleText.baseline; leftMargin: 8; right: valueText.left; rightMargin: 8 }
        text: panel.note
        color: S.dim
        font.pixelSize: 11
        elide: Text.ElideRight
    }
    PlainText {
        id: valueText
        anchors { right: parent.right; baseline: titleText.baseline; rightMargin: 14 }
        text: panel.value
        color: panel.valueColor
        font.pixelSize: 18
        font.weight: Font.DemiBold
    }
    PlainText {
        visible: panel.drillable
        anchors { right: valueText.left; baseline: titleText.baseline; rightMargin: 12 }
        text: qsTr("Details ›")
        color: drillHover.hovered ? theme.accent : S.faint
        font.pixelSize: 11
    }
    HoverHandler { id: drillHover; enabled: panel.drillable; cursorShape: Qt.PointingHandCursor }
    TapHandler { enabled: panel.drillable; onTapped: panel.opened() }

    Item {
        id: body
        clip: true
        anchors { fill: parent; topMargin: 36; leftMargin: 14; rightMargin: 14; bottomMargin: 12 }
    }
}

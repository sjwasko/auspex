import QtQuick
import "Style.js" as S

// A small label for a state or a number, after shadcn/ui's Badge: a quiet
// outline by default, tinted in `tone` when it carries a state. It is never
// clickable; UiButton is.
Rectangle {
    id: badge
    property string text
    property color tone: "transparent"   // a state colour: tints the fill, border and text
    property bool dot: false              // a small dot before the text
    property color dotColor: toned ? tone : theme.faint
    property bool strong: false           // DemiBold text
    property int fontSize: 11
    property string tip
    readonly property bool toned: tone.a > 0

    implicitHeight: 22
    // From the text's own size, not the row's: the text shortens to fit the badge.
    implicitWidth: (text !== "" ? label.implicitWidth : 0) + (dot ? 13 : 0) + 16
    radius: Math.min(height / 2, theme.radiusMd)
    color: toned ? S.tint(tone, 0.12) : "transparent"
    border.color: toned ? S.tint(tone, 0.35) : theme.border

    Row {
        id: row
        anchors.centerIn: parent
        spacing: 6
        Rectangle {
            visible: badge.dot
            width: 7; height: 7; radius: 3.5
            anchors.verticalCenter: parent.verticalCenter
            color: badge.dotColor
        }
        PlainText {
            id: label
            visible: badge.text !== ""
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, badge.width - 16 - (badge.dot ? 13 : 0))
            elide: Text.ElideRight
            text: badge.text
            color: badge.toned ? badge.tone : theme.dim
            font.pixelSize: badge.fontSize
            font.weight: badge.strong ? Font.DemiBold : Font.Medium
        }
    }

    HoverHandler { id: hover; enabled: badge.tip !== "" }
    UiToolTip { visible: badge.tip !== "" && hover.hovered; text: badge.tip }
}

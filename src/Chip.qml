import QtQuick
import QtQuick.Controls
import "Style.js" as S

// The one pill used for buttons, toggles, filters, badges and status:
// a quiet outline by default, tinted in `tone` when it carries a state,
// accent-bordered when checked. Set clickable for hover and a pointer.
Rectangle {
    id: chip
    property string text
    property color tone: "transparent"   // a state colour: tints the fill, border and text
    property bool checked: false
    property bool clickable: false
    property bool dot: false              // a small dot before the text
    property color dotColor: toned ? tone : theme.faint
    property bool strong: false           // DemiBold text
    property int fontSize: 12
    property string tip
    readonly property bool toned: tone.a > 0
    readonly property bool hovered: hover.hovered
    default property alias extra: row.data
    signal clicked()

    implicitHeight: 26
    implicitWidth: row.implicitWidth + (text !== "" ? 20 : 12)
    radius: Math.min(height / 2, theme.radius)
    color: toned ? S.tint(tone, hovered && clickable ? 0.2 : 0.12)
         : checked ? theme.selected : hovered && clickable ? theme.hover : "transparent"
    border.color: toned ? S.tint(tone, 0.5) : checked ? theme.accent : hovered && clickable ? theme.faint : theme.border

    Row {
        id: row
        anchors.centerIn: parent
        spacing: 6
        Rectangle {
            visible: chip.dot
            width: 7; height: 7; radius: 3.5
            anchors.verticalCenter: parent.verticalCenter
            color: chip.dotColor
        }
        PlainText {
            visible: chip.text !== ""
            anchors.verticalCenter: parent.verticalCenter
            text: chip.text
            color: chip.toned ? chip.tone : chip.checked || chip.hovered && chip.clickable ? theme.text : theme.dim
            font.pixelSize: chip.fontSize
            font.weight: chip.strong || chip.checked ? Font.DemiBold : Font.Normal
        }
    }

    HoverHandler { id: hover; enabled: chip.clickable || chip.tip !== ""; cursorShape: chip.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor }
    TapHandler { enabled: chip.clickable; onTapped: chip.clicked() }
    ToolTip.visible: chip.tip !== "" && hover.hovered
    ToolTip.delay: 400
    ToolTip.text: chip.tip
}

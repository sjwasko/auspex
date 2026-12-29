import QtQuick
import QtQuick.Templates as T
import "Style.js" as S

// Every button in the window, after shadcn/ui's Button. variant is "default"
// (the one main action, in Omarchy's accent), "outline", "ghost" or "tab"
// (inside a Segmented). selected marks a toggle that is on.
T.Button {
    id: button
    property string variant: "outline"
    property color tone: "transparent"    // a state colour, for a button that shows one
    property bool selectable: false
    property bool selected: false
    property int fontSize: 12
    property string tip
    readonly property bool toned: tone.a > 0
    readonly property bool primary: variant === "default"
    readonly property color ink: primary ? theme.accentForeground : toned ? tone
                                 : selected || hovered || variant === "outline" ? theme.text : theme.dim

    implicitHeight: 28
    implicitWidth: Math.max(implicitHeight, implicitContentWidth + leftPadding + rightPadding)
    leftPadding: 12; rightPadding: 12
    topPadding: 0; bottomPadding: 0
    hoverEnabled: true
    // A click leaves the keys with the window's shortcuts; Tab focuses.
    focusPolicy: Qt.TabFocus
    opacity: enabled ? 1 : 0.5
    Keys.onReturnPressed: click()
    Keys.onEnterPressed: click()
    Accessible.name: text !== "" ? text : tip
    Accessible.description: text !== "" ? tip : ""
    Accessible.selectable: selectable
    Accessible.selected: selected

    contentItem: PlainText {
        text: button.text
        color: button.ink
        font.pixelSize: button.fontSize
        font.weight: button.primary || button.selected ? Font.DemiBold : Font.Medium
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }
    background: Rectangle {
        radius: Math.min(height / 2, theme.radiusMd)
        color: button.primary ? S.tint(theme.accent, button.down ? 0.8 : button.hovered ? 0.9 : 1)
             : button.toned ? S.tint(button.tone, button.hovered ? 0.2 : 0.12)
             : button.variant === "tab" ? (button.selected ? theme.panel : "transparent")
             : button.selected || button.down ? theme.selected : button.hovered ? theme.hover : "transparent"
        border.width: button.primary || button.variant === "ghost" || button.variant === "tab" && !button.selected ? 0 : 1
        border.color: button.toned ? S.tint(button.tone, 0.5) : button.selected && button.variant === "outline" ? theme.accentText : theme.input
        FocusRing { shown: button.visualFocus; corner: parent.radius }
    }

    HoverHandler { cursorShape: Qt.PointingHandCursor }
    UiToolTip { visible: button.tip !== "" && (button.hovered || button.visualFocus); text: button.tip }
}

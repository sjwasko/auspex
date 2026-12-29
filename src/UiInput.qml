import QtQuick
import QtQuick.Templates as T
import "Style.js" as S

// Every text box, after shadcn/ui's Input. invalid turns its edge red.
T.TextField {
    id: input
    property bool invalid: false

    implicitWidth: 200
    implicitHeight: 34
    leftPadding: 12; rightPadding: 12
    topPadding: 0; bottomPadding: 0
    verticalAlignment: TextInput.AlignVCenter
    color: theme.text
    placeholderTextColor: theme.faint
    selectionColor: theme.accent
    selectedTextColor: theme.accentForeground
    selectByMouse: true
    font.pixelSize: 13
    opacity: enabled ? 1 : 0.5
    Accessible.name: placeholderText

    PlainText {
        visible: input.text === "" && input.preeditText === ""
        x: input.leftPadding
        width: input.width - input.leftPadding - input.rightPadding
        height: input.height
        verticalAlignment: Text.AlignVCenter
        text: input.placeholderText
        color: input.placeholderTextColor
        font: input.font
        elide: Text.ElideRight
    }
    background: Rectangle {
        radius: Math.min(height / 2, theme.radiusMd)
        color: theme.dark ? S.tint(theme.input, 0.3) : "transparent"
        border.color: input.invalid ? theme.bad : theme.input
        FocusRing { shown: input.activeFocus; corner: parent.radius; tone: input.invalid ? theme.bad : theme.ring }
    }
}

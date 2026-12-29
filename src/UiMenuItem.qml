import QtQuick
import QtQuick.Templates as T
import "Style.js" as S

// One row of a menu, after shadcn/ui's DropdownMenu.
T.MenuItem {
    id: item
    property bool destructive: false
    implicitWidth: 200
    implicitHeight: visible ? 32 : 0
    leftPadding: 10; rightPadding: 10
    opacity: enabled ? 1 : 0.5
    contentItem: PlainText {
        text: item.text
        color: item.destructive ? theme.bad : theme.text
        font.pixelSize: 13
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }
    background: Rectangle {
        radius: theme.radiusSm
        color: !item.highlighted ? "transparent" : item.destructive ? S.tint(theme.bad, 0.12) : theme.selected
    }
}

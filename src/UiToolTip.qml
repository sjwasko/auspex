import QtQuick
import QtQuick.Controls

// shadcn/ui's Tooltip: the text and background colours swapped.
ToolTip {
    id: tip
    delay: 400
    padding: 6
    leftPadding: 10; rightPadding: 10
    contentItem: PlainText { text: tip.text; color: theme.window; font.pixelSize: 12 }
    background: Rectangle { color: theme.text; radius: theme.radiusMd }
}

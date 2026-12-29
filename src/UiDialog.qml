import QtQuick
import QtQuick.Controls

// A modal box, after shadcn/ui's Dialog: a bordered card over a dark scrim.
Dialog {
    id: dialog
    anchors.centerIn: parent
    modal: true
    padding: 24
    topPadding: 12
    background: Rectangle { color: theme.panel; border.color: theme.border; radius: theme.radius }
    Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, 0.5) }
    header: PlainText {
        text: dialog.title
        color: theme.text
        font.pixelSize: 18
        font.weight: Font.DemiBold
        leftPadding: 24; rightPadding: 24; topPadding: 22
        elide: Text.ElideRight
    }
}

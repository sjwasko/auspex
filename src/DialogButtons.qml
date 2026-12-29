import QtQuick
import QtQuick.Layouts

// The foot of a UiDialog: Cancel, then the one main action.
Item {
    id: root
    property string action
    property bool ready: true
    signal cancelled()
    signal confirmed()
    implicitHeight: 34 + 20
    RowLayout {
        anchors { right: parent.right; top: parent.top; rightMargin: 24 }
        spacing: 8
        UiButton { implicitHeight: 34; fontSize: 13; text: qsTr("Cancel"); onClicked: root.cancelled() }
        UiButton { variant: "default"; implicitHeight: 34; fontSize: 13; enabled: root.ready; text: root.action; onClicked: root.confirmed() }
    }
}

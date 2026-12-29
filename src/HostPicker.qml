import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "Style.js" as S

// The host on screen, and a drop-down of all of them, after shadcn/ui's
// Select. Closed, it still says when another host needs a look.
ColumnLayout {
    id: root
    property var ui
    readonly property bool open: list.visible
    // Hosts off screen that are hot or that auspex lost.
    readonly property var troubled: backend.hosts.filter(function (h, i) {
        return i !== backend.currentIndex && (ui.hostHot(h) || h.status === "error" || h.status === "stale")
    })
    signal menuRequested(var host, int index, var item, real x, real y)

    function isMenuKey(event) {
        return event.key === Qt.Key_Menu || event.key === Qt.Key_F10 && event.modifiers & Qt.ShiftModifier
    }
    spacing: 6

    RowLayout {
        spacing: 6
        PlainText { text: qsTr("Host"); color: theme.dim; font.pixelSize: 11; font.weight: Font.DemiBold; Layout.fillWidth: true }
        Badge {
            visible: root.troubled.length > 0
            implicitHeight: 18; fontSize: 10; strong: true
            tone: theme.bad
            text: root.troubled.length === 1 ? qsTr("Check %1").arg(root.troubled[0].name) : qsTr("Check %1 hosts").arg(root.troubled.length)
            tip: root.troubled.map(function (h) { return h.name + ": " + (root.ui.hostHot(h) ? qsTr("hot") : root.ui.statusText(h)) }).join(", ")
            Layout.maximumWidth: 150
        }
    }

    HostRow {
        id: trigger
        Layout.fillWidth: true
        host: backend.current
        number: backend.currentIndex
        ui: root.ui
        chevron: true
        border.color: hot ? theme.bad : theme.input
        TapHandler { onTapped: list.visible ? list.close() : list.open() }
        // Right-click: watch this host as root, reconnect it or remove it.
        TapHandler {
            acceptedButtons: Qt.RightButton
            onTapped: function (point) { root.menuRequested(backend.current, backend.currentIndex, trigger, point.position.x, point.position.y) }
        }
        Pressable {
            Accessible.role: Accessible.ComboBox
            label: qsTr("Host: %1, %2").arg(backend.current ? backend.current.name : "").arg(root.ui.statusText(backend.current))
            onActivated: list.open()
            Keys.onDownPressed: list.open()
            // The Menu key, or Shift+F10, is the keyboard's right-click.
            Keys.onPressed: function (event) {
                if (!root.isMenuKey(event)) return
                event.accepted = true
                root.menuRequested(backend.current, backend.currentIndex, trigger, 12, trigger.height)
            }
        }

        Popup {
            id: list
            y: trigger.height + 4
            width: trigger.width
            // About seven hosts, then it scrolls.
            height: Math.min(view.contentHeight, 364) + 8
            padding: 4
            focus: true
            closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
            background: Rectangle { color: theme.panel; border.color: theme.border; radius: theme.radiusMd }
            onAboutToShow: view.currentIndex = backend.currentIndex
            onOpened: { view.positionViewAtIndex(view.currentIndex, ListView.Contain); view.forceActiveFocus() }
            function pick(index) { backend.currentIndex = index; close() }

            contentItem: ListView {
                id: view
                objectName: "hostList"
                clip: true
                focus: true
                spacing: 2
                model: backend.hosts
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                Accessible.role: Accessible.List
                Accessible.name: qsTr("Hosts")
                Keys.onReturnPressed: list.pick(currentIndex)
                Keys.onEnterPressed: list.pick(currentIndex)
                Keys.onSpacePressed: list.pick(currentIndex)
                Keys.onPressed: function (event) {
                    if (!root.isMenuKey(event) || !currentItem) return
                    event.accepted = true
                    root.menuRequested(backend.hosts[currentIndex], currentIndex, currentItem, 12, currentItem.height)
                }
                delegate: HostRow {
                    id: choice
                    required property var modelData
                    required property int index
                    width: ListView.view.width
                    host: modelData
                    number: index
                    ui: root.ui
                    current: backend.currentIndex === index
                    lit: ListView.isCurrentItem
                    removable: backend.hosts.length > 1
                    border.color: hot ? theme.bad : current ? theme.accentText : "transparent"
                    Accessible.role: Accessible.ListItem
                    Accessible.name: modelData.name + ", " + root.ui.statusText(modelData)
                    Accessible.selected: current
                    Accessible.onPressAction: list.pick(index)
                    onHoveredChanged: if (hovered) view.currentIndex = index
                    onRemoved: backend.removeHost(index)
                    TapHandler { onTapped: list.pick(choice.index) }
                    TapHandler {
                        acceptedButtons: Qt.RightButton
                        onTapped: function (point) { root.menuRequested(choice.modelData, choice.index, choice, point.position.x, point.position.y) }
                    }
                }
            }
        }
    }

    // Ctrl+1–9 works with the list open too, and closes it.
    Connections { target: backend; function onCurrentChanged() { list.close() } }
}

import QtQuick
import QtQuick.Layouts
import "Style.js" as S
import "Format.js" as F

// A host at a glance: state, name, temperature, load. The host picker shows
// one for the host on screen and lists the rest with it.
Rectangle {
    id: row
    property var host
    property int number: 0             // its place in the list, from 0
    property var ui                    // the window, for its host functions
    property bool current: false
    property bool lit: hover.hovered   // hovered, or reached with the arrow keys
    property bool removable: false
    property bool chevron: false
    readonly property bool hovered: hover.hovered
    readonly property bool hot: ui.hostHot(host)
    readonly property var temp: ui.hostTemp(host)
    readonly property var watts: ui.hostWatts(host)
    signal removed()

    implicitHeight: 50
    radius: theme.radiusMd
    color: lit ? theme.selected : "transparent"

    HoverHandler { id: hover; cursorShape: Qt.PointingHandCursor }
    RowLayout {
        anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
        spacing: 9
        Rectangle { width: 8; height: 8; radius: 4; color: row.ui.statusColor(row.host) }
        ColumnLayout {
            spacing: 3
            Layout.fillWidth: true
            RowLayout {
                spacing: 5
                Layout.fillWidth: true
                PlainText { text: row.host ? row.host.name : ""; color: theme.text; font.pixelSize: 13; font.weight: Font.DemiBold; elide: Text.ElideRight; Layout.fillWidth: true }
                Badge {
                    visible: !!row.host && row.host.elevated
                    implicitHeight: 17; fontSize: 10
                    text: qsTr("root"); tone: theme.warn
                }
                Badge {
                    visible: row.temp !== null
                    implicitHeight: 17; fontSize: 10; strong: true
                    text: F.temp(row.temp)
                    tone: row.temp >= 60 ? S.heat(row.temp, theme) : "transparent"
                }
                PlainText {
                    visible: !row.chevron && row.number < 9 && !(row.removable && row.hovered)
                    text: qsTr("Ctrl %1").arg(row.number + 1)
                    color: theme.faint; font.pixelSize: 10
                }
                PlainText {
                    visible: row.removable && row.hovered
                    text: "×"
                    color: removeHover.hovered ? theme.bad : theme.dim
                    font.pixelSize: 16
                    Layout.preferredHeight: 17
                    verticalAlignment: Text.AlignVCenter
                    HoverHandler { id: removeHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { gesturePolicy: TapHandler.ReleaseWithinBounds; onTapped: row.removed() }
                    UiToolTip { visible: removeHover.hovered; text: qsTr("Remove from dashboard") }
                }
            }
            PlainText {
                Layout.fillWidth: true
                elide: Text.ElideRight
                text: !row.ui.live(row.host) ? row.ui.statusText(row.host)
                      : [qsTr("CPU %1").arg(F.pct(row.host.sample.cpu.util)),
                         qsTr("GPU %1").arg(F.pct(row.host.sample.gpu ? row.host.sample.gpu.busy : null)),
                         row.watts === null ? "" : F.watts(row.watts)].filter(function (t) { return t }).join(" · ")
                color: row.hot ? theme.bad : theme.dim
                font.pixelSize: 11
            }
        }
        PlainText { visible: row.chevron; text: "▾"; color: theme.dim; font.pixelSize: 12 }
    }
}

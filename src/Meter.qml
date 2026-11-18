import QtQuick
import QtQuick.Layouts
import "Style.js" as S

// Label, value, and a thin bar showing how full it is.
RowLayout {
    id: meter
    property string label
    property string value
    property real fraction: 0      // 0..1, or negative to hide the bar
    property color color: S.cpu
    spacing: 10
    Layout.fillWidth: true

    PlainText {
        text: meter.label
        color: S.dim
        font.pixelSize: 12
        Layout.preferredWidth: 104
        elide: Text.ElideRight
    }
    PlainText {
        text: meter.value
        color: S.text
        font.pixelSize: 12
        font.weight: Font.DemiBold
        horizontalAlignment: Text.AlignRight
        Layout.preferredWidth: 118
    }
    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: 6
        radius: Math.min(3, theme.radius)
        color: S.track
        visible: meter.fraction >= 0
        Rectangle {
            width: parent.width * Math.max(0, Math.min(1, meter.fraction))
            height: parent.height
            radius: parent.radius
            color: meter.color
            Behavior on width { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }
        }
    }
    Item { Layout.fillWidth: true; visible: meter.fraction < 0 }
}

import QtQuick
import QtQuick.Layouts
import "Style.js" as S

// A small caption over a value.
ColumnLayout {
    id: stat
    property string label
    property string value
    property color color: S.text
    spacing: 2
    PlainText { text: stat.label; color: S.dim; font.pixelSize: 11 }
    PlainText { text: stat.value; color: stat.color; font.pixelSize: 15; font.weight: Font.DemiBold }
}

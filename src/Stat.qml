import QtQuick
import QtQuick.Layouts

// A small caption over a value.
ColumnLayout {
    id: stat
    property string label
    property string value
    property color color: theme.text
    spacing: 3
    PlainText {
        text: stat.label
        color: theme.dim
        font.pixelSize: 10
        font.weight: Font.DemiBold
        font.capitalization: Font.AllUppercase
        font.letterSpacing: 0.6
    }
    PlainText { text: stat.value; color: stat.color; font.pixelSize: 15; font.weight: Font.DemiBold }
}

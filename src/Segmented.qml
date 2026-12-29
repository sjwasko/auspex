import QtQuick

// A row of choices where one is on, after shadcn/ui's Tabs.
// model is a list of { id, label }.
Rectangle {
    id: root
    property var model: []
    property var current
    signal picked(var id)

    implicitWidth: row.implicitWidth + 6
    implicitHeight: 30
    radius: Math.min(height / 2, theme.radius)
    color: theme.track

    Row {
        id: row
        x: 3; y: 3
        Repeater {
            model: root.model
            UiButton {
                required property var modelData
                variant: "tab"
                implicitHeight: 24
                leftPadding: 10; rightPadding: 10
                selectable: true
                selected: root.current === modelData.id
                text: modelData.label
                onClicked: root.picked(modelData.id)
            }
        }
    }
}

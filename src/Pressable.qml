import QtQuick

// Lets a row or card that is clicked with a TapHandler be reached and pressed
// from the keyboard and by a screen reader. Fill the clickable item with it.
Item {
    id: root
    property string label
    property bool selected: false
    property real corner: theme.radiusMd
    property bool inset: true
    // Clicks don't focus it, so focus always came from the keyboard.
    readonly property bool visualFocus: activeFocus
    signal activated()

    anchors.fill: parent
    activeFocusOnTab: enabled
    Accessible.role: Accessible.Button
    Accessible.name: label
    Accessible.focusable: true
    Accessible.selectable: true
    Accessible.selected: selected
    Accessible.onPressAction: activated()
    Keys.onSpacePressed: activated()
    Keys.onReturnPressed: activated()
    Keys.onEnterPressed: activated()

    FocusRing { shown: root.visualFocus; inset: root.inset; corner: root.corner }
}

import QtQuick
import "Style.js" as S

// A segmented LED meter like TMOG's: lit segments from the start up to the
// value, coloured by their position from green to red.
Item {
    id: led
    property real value: 0          // 0..1
    property bool vertical: false
    property int segments: 30
    property real gap: 2

    readonly property real segment: ((vertical ? height : width) - gap * (segments - 1)) / segments

    Repeater {
        model: led.segments
        delegate: Rectangle {
            required property int index
            readonly property bool lit: led.value > 0.004 && (index + 0.5) / led.segments <= Math.max(led.value, 0.5 / led.segments)
            x: led.vertical ? 0 : index * (led.segment + led.gap)
            y: led.vertical ? led.height - (index + 1) * led.segment - index * led.gap : 0
            width: led.vertical ? led.width : led.segment
            height: led.vertical ? led.segment : led.height
            radius: Math.min(1.5, theme.radius)
            color: S.led(index / Math.max(1, led.segments - 1), lit, theme.dark)
        }
    }
}

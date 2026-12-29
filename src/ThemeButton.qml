import QtQuick

// Sun, moon, or a half-lit disc for "follow the system". A click (or T)
// moves system → light → dark.
UiButton {
    id: button
    leftPadding: 0; rightPadding: 0
    implicitWidth: implicitHeight
    tip: (theme.mode === "light" ? qsTr("Theme: light") : theme.mode === "dark" ? qsTr("Theme: dark")
          : theme.dark ? qsTr("Theme: system (dark now)") : qsTr("Theme: system (light now)")) + qsTr(" · T to change")
    onClicked: theme.cycleMode()

    Canvas {
        id: icon
        anchors.centerIn: parent
        width: 14; height: 14
        readonly property color ink: button.ink
        onInkChanged: requestPaint()
        Connections { target: theme; function onPaletteChanged() { icon.requestPaint() } }
        onPaint: {
            var ctx = getContext("2d"), c = width / 2
            ctx.reset()
            ctx.fillStyle = ink
            ctx.strokeStyle = ink
            ctx.lineWidth = 1.5
            ctx.lineCap = "round"
            if (theme.mode === "light") {
                ctx.beginPath(); ctx.arc(c, c, 3, 0, 2 * Math.PI); ctx.fill()
                for (var i = 0; i < 8; i++) {
                    var a = i * Math.PI / 4
                    ctx.beginPath()
                    ctx.moveTo(c + Math.cos(a) * 5, c + Math.sin(a) * 5)
                    ctx.lineTo(c + Math.cos(a) * 6.5, c + Math.sin(a) * 6.5)
                    ctx.stroke()
                }
            } else if (theme.mode === "dark") {
                ctx.beginPath(); ctx.arc(c, c, 6, 0, 2 * Math.PI); ctx.fill()
                ctx.globalCompositeOperation = "destination-out"
                ctx.beginPath(); ctx.arc(c + 3.5, c - 2.5, 5, 0, 2 * Math.PI); ctx.fill()
            } else {
                ctx.beginPath(); ctx.arc(c, c, 5.5, 0, 2 * Math.PI); ctx.stroke()
                ctx.beginPath(); ctx.arc(c, c, 5.5, Math.PI / 2, 3 * Math.PI / 2); ctx.fill()
            }
        }
    }
}

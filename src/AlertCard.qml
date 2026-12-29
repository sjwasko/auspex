import QtQuick
import QtQuick.Layouts
import "Style.js" as S
import "Format.js" as F
import "Episode.js" as E

// One alert episode: a coloured rail for its severity, what happened, when
// and for how long, and the peaks behind it.
Rectangle {
    id: card
    property var episode
    property bool selected: false
    property bool showHost: false
    property bool compact: false
    property real now: Date.now()
    readonly property color tone: E.tone(episode, theme)
    signal clicked()
    signal doubleClicked()

    implicitHeight: col.implicitHeight + (compact ? 12 : 16)
    radius: theme.radiusMd
    color: selected ? S.tint(tone, 0.12) : hover.hovered ? theme.hover : (episode && episode.active ? S.tint(tone, 0.06) : "transparent")
    border.color: selected ? S.tint(tone, 0.6) : episode && episode.active ? S.tint(tone, 0.35) : theme.border

    Rectangle {
        width: 3; radius: 1.5
        anchors { left: parent.left; top: parent.top; bottom: parent.bottom; margins: 6 }
        color: card.tone
        opacity: card.episode && card.episode.active ? 1 : 0.55
    }

    ColumnLayout {
        id: col
        anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; leftMargin: 16; rightMargin: 10 }
        spacing: 2
        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            PlainText {
                Layout.fillWidth: true
                text: E.title(card.episode)
                color: card.tone
                font.pixelSize: card.compact ? 12 : 13
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            Rectangle {
                visible: card.episode && card.episode.active
                width: 7; height: 7; radius: 3.5
                color: card.tone
                SequentialAnimation on opacity {
                    running: card.episode && card.episode.active
                    loops: Animation.Infinite
                    NumberAnimation { to: 0.3; duration: 900 }
                    NumberAnimation { to: 1; duration: 900 }
                }
            }
        }
        PlainText {
            Layout.fillWidth: true
            text: [card.showHost ? card.episode.host : "", F.when(card.episode ? card.episode.start : null), card.episode ? E.span(card.episode, card.now) : ""]
                  .filter(function (s) { return s }).join(" · ")
            color: theme.dim
            font.pixelSize: 11
            elide: Text.ElideRight
        }
        PlainText {
            visible: !card.compact && text !== ""
            Layout.fillWidth: true
            text: card.episode ? E.detail(card.episode) : ""
            color: theme.faint
            font.pixelSize: 11
            elide: Text.ElideRight
        }
    }

    Pressable {
        // Lists of alerts rebuild as numbers change, which would drop the focus:
        // the keyboard reaches them with F and the arrow keys instead.
        activeFocusOnTab: false
        label: [E.title(card.episode), card.showHost && card.episode ? card.episode.host : "", card.episode && card.episode.active ? qsTr("Active now") : ""]
               .filter(function (s) { return s }).join(", ")
        selected: card.selected
        corner: card.radius
        onActivated: card.clicked()
    }
    HoverHandler { id: hover; cursorShape: Qt.PointingHandCursor }
    TapHandler {
        onTapped: card.clicked()
        onDoubleTapped: card.doubleClicked()
    }
}

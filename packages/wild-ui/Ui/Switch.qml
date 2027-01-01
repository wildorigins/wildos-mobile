import QtQuick

// The board's switch: a 52 by 32 track with 9 corners, the accent when on
// and #2d3038 when off, and a 24 knob with 6 corners inset by 4 in both
// states: white when off, the dark text-on-accent colour when on. Tapping
// emits toggled(); bind checked to the real state and let the state change
// move the knob.
Item {
    id: sw
    property bool checked: false
    property bool busy: false
    signal toggled(bool checked)

    implicitWidth: Theme.u(52)
    implicitHeight: Theme.u(32)
    opacity: enabled ? 1 : 0.4
    Accessible.role: Accessible.CheckBox
    Accessible.checkable: true
    Accessible.checked: checked

    Rectangle {
        anchors.fill: parent
        radius: Theme.u(9)
        color: Theme.switchTrack
    }
    AccentFill {
        anchors.fill: parent
        radius: Theme.u(9)
        opacity: sw.checked ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Theme.ms(350) } }
    }
    Rectangle {
        width: Theme.u(24)
        height: width
        radius: Theme.u(6)
        y: Theme.u(4)
        x: sw.checked ? Theme.u(24) : Theme.u(4)
        color: sw.checked ? Theme.accentInk : "#ffffff"
        opacity: sw.busy ? 0.6 : 1
        Behavior on color { ColorAnimation { duration: Theme.ms(350) } }
        // The board's slight overshoot, cubic-bezier(.3, 1.4, .5, 1).
        Behavior on x { enabled: !Theme.reducedMotion; SpringAnimation { spring: Theme.qtSoft.spring; damping: Theme.qtSoft.damping; epsilon: 0.25 } }
    }
    MouseArea {
        anchors.fill: parent
        anchors.margins: -Theme.u(6)
        cursorShape: Qt.PointingHandCursor
        onClicked: if (!sw.busy) sw.toggled(!sw.checked)
    }
}

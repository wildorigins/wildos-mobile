import QtQuick
import Wild.Ui

// The boards' switch: 52 by 32, 9 corners, a 24 knob with 6 corners that
// springs across, dark on the accent when on.
Rectangle {
    id: sw
    property bool on: false
    width: Theme.u(52)
    height: Theme.u(32)
    radius: Theme.u(9)
    color: on ? "#8fb4ff" : "#2d3038"
    Behavior on color { ColorAnimation { duration: Theme.ms(200) } }
    Accessible.role: Accessible.CheckBox
    Accessible.checked: on

    Spring {
        id: knobX
        token: Theme.springBounce
        to: sw.on ? Theme.u(24) : Theme.u(4)
    }
    Rectangle {
        x: Theme.reducedMotion ? (sw.on ? Theme.u(24) : Theme.u(4)) : knobX.value
        y: Theme.u(4)
        width: Theme.u(24)
        height: width
        radius: Theme.u(6)
        color: sw.on ? Theme.accentInk : "#ffffff"
        Behavior on color { ColorAnimation { duration: Theme.ms(200) } }
    }
}

import QtQuick
import Wild.Ui
import WildSettings.Backend

// First-run setup, as the "First run" and Setup-01..15 boards draw it:
// Hello, Before you start, Get connected, Updates, Your choices, Add a
// fingerprint (only where the sensor works), Make it yours, Getting around,
// the gesture practice and You're all set, which opens home through the W.
// There is no Screen lock step: the PIN was chosen at the first start's
// unlock screen, which encrypted the phone with it. Every choice applies as
// it is made, to the same settings the Settings app changes.
Item {
    id: page
    objectName: "welcome"
    property string title: ""
    property Item pageStack
    signal back()

    IniFile { id: styleConf; name: "style" }
    IniFile { id: shellConf; name: "shell" }

    readonly property bool hasFinger: Fingerprint.available
    readonly property var steps: ["hello", "terms", "connect", "update", "privacy"]
        .concat(hasFinger ? ["finger"] : []).concat(["look", "nav", "practice", "done"])
    property int i: 0
    property int dir: 1
    property string sheet: ""
    property bool offline: false
    readonly property string cur: steps[i]

    function go(name) {
        let n = steps.indexOf(name)
        if (n < 0) return
        const fwd = n > i
        if (name === "update" && offline) n = steps.indexOf(fwd ? "privacy" : "connect")
        if (name === "practice" && navm === "b") n = steps.indexOf(fwd ? "done" : "nav")
        dir = n >= i ? 1 : -1
        sheet = ""
        dropKeyboard()
        i = n
        if (steps[n] === "update") runUpdate()
    }
    // The keyboard follows the focused field, so it only goes away once no
    // field has focus: after a sheet closes or the step changes.
    function dropKeyboard() {
        pw.focus = false
        page.forceActiveFocus()
        Qt.inputMethod.hide()
    }
    onSheetChanged: if (sheet !== "pw") dropKeyboard()
    function next() { if (i + 1 < steps.length) go(steps[i + 1]) }
    function previous() {
        if (cur === "practice") { pr = 0; prOk = false }
        if (i > 0) go(steps[i - 1])
    }

    // The progress diamonds: one per step from Before you start to Getting
    // around; the practice shares Getting around's.
    readonly property var dsteps: steps.filter(s => s !== "hello" && s !== "practice" && s !== "done")
    readonly property int dcur: dsteps.indexOf(cur === "practice" ? "nav" : cur)

    readonly property color soft: Qt.rgba(232 / 255, 236 / 255, 248 / 255, 0.72)
    readonly property color softer: Qt.rgba(232 / 255, 236 / 255, 248 / 255, 0.62)
    readonly property color label: Qt.rgba(232 / 255, 236 / 255, 248 / 255, 0.6)

    readonly property var icons: ({
        back: '<path d="M15 5l-7 7 7 7"/>',
        globe: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.5 3.5 5.5 3.5 9s-1 6.5-3.5 9c-2.5-2.5-3.5-5.5-3.5-9S9.5 5.5 12 3z"/>',
        phone: '<path d="M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2"/>',
        a11y: '<circle cx="12" cy="4.5" r="2"/><path d="M5 8.5l7 1.5 7-1.5M12 10v5M9 21l3-6 3 6"/>',
        sim: '<path d="M7 3h7l4 4v14H7z"/><rect x="9.5" y="11" width="6" height="7" rx="1"/>',
        lock: '<rect x="5" y="11" width="14" height="9" rx="2.5"/><path d="M8.5 11V8a3.5 3.5 0 0 1 7 0v3"/>',
        check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
        location: '<path d="M12 21s-7-6.1-7-11.5a7 7 0 0 1 14 0C19 14.9 12 21 12 21z"/><circle cx="12" cy="9.5" r="2.5"/>',
        scan: '<path d="M5 12.5a10 10 0 0 1 14 0M8.5 16a5 5 0 0 1 7 0M12 19.5h.01"/>',
        crash: '<rect x="7" y="7" width="10" height="13" rx="5"/><path d="M12 7V4M9 4l1.5 2M15 4l-1.5 2M3 13h4M17 13h4M4 8l3 2M20 8l-3 2M4 19l3-2M20 19l-3-2"/>',
        update: '<path d="M20 12a8 8 0 1 1-2.4-5.7M20 4v5h-5"/>',
        clock: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
        store: '<path d="M4 8l8-4 8 4v8l-8 4-8-4zM4 8l8 4 8-4M12 12v8"/>',
        mag: '<circle cx="11" cy="11" r="7"/><path d="M21 21l-4.3-4.3M11 8v6M8 11h6"/>',
        text: '<path d="M4 20l6-16 6 16M6.5 14h7M17 20v-7M14.5 15.5h5"/>',
        display: '<rect x="2.5" y="4" width="19" height="13" rx="2"/><path d="M8 21h8M12 17v4"/>',
        bold: '<path d="M7 4h6a4 4 0 0 1 0 8H7zM7 12h7a4 4 0 0 1 0 8H7z"/>',
        motion: '<path d="M3 12h4l3-7 4 14 3-7h4"/>',
        up: '<path d="M12 19V5M6 11l6-6 6 6"/>'
    })

    // The board's Wi-Fi fan in its 16 by 12 box: the outer arcs fade to 28%
    // as the signal weakens.
    function fan(strength) {
        const mid = strength >= 34 ? 1 : 0.28, outer = strength >= 67 ? 1 : 0.28
        return "data:image/svg+xml;utf8," + encodeURIComponent(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 12">'
            + '<path d="M8 11.6 5.3 8.6A4 4 0 0 1 10.7 8.6Z" fill="#fff"/>'
            + '<path d="M3.1 6.2A7.2 7.2 0 0 1 12.9 6.2L11.6 7.6A5.3 5.3 0 0 0 4.4 7.6Z" fill="#fff" opacity="' + mid + '"/>'
            + '<path d="M0.6 3.4A11 11 0 0 1 15.4 3.4L14.1 4.9A9.1 9.1 0 0 0 1.9 4.9Z" fill="#fff" opacity="' + outer + '"/></svg>')
    }

    Rectangle { anchors.fill: parent; color: "#000000" }

    // Each step: the boards' column, 92 from the top (60 on Hello and All
    // set), 22 at the sides and 30 at the foot, sliding in 26 from the side
    // it is heading.
    component Screen: Item {
        id: scr
        property string name
        property real topPad: 92
        default property alias content: body.data
        property alias footer: foot.data
        property bool scrolls: true
        readonly property bool here: page.cur === name
        anchors.fill: parent
        visible: here
        Spring { id: enterX; token: Theme.springSoft; to: 0 }
        Spring { id: enterO; token: Theme.springSoft; precision: 0.001; to: 1 }
        onHereChanged: if (here && !Theme.reducedMotion) {
            enterX.jump(Theme.u(26) * page.dir)
            enterX.release(0)
            enterO.jump(0)
            enterO.release(1)
        }
        opacity: Theme.reducedMotion ? 1 : Math.max(0, Math.min(1, enterO.value))
        transform: Translate { x: Theme.reducedMotion ? 0 : enterX.value }
        Flickable {
            id: flick
            anchors.fill: parent
            anchors.topMargin: Theme.u(scr.topPad)
            anchors.leftMargin: Theme.u(22)
            anchors.rightMargin: Theme.u(22)
            anchors.bottomMargin: Theme.u(30) + Theme.bottomInset + (foot.children.length > 0 ? foot.height + Theme.u(14) : 0)
            contentHeight: scr.scrolls ? body.implicitHeight : height
            interactive: scr.scrolls && contentHeight > height
            boundsBehavior: Flickable.StopAtBounds
            clip: scr.scrolls
            Column {
                id: body
                width: flick.width
                height: scr.scrolls ? implicitHeight : flick.height
            }
        }
        Column {
            id: foot
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.leftMargin: Theme.u(22)
            anchors.rightMargin: Theme.u(22)
            anchors.bottomMargin: Theme.u(30) + Theme.bottomInset
            spacing: Theme.u(6)
        }
    }
    component Title: Text {
        width: parent ? parent.width : 0
        color: "#ffffff"
        wrapMode: Text.WordWrap
        lineHeight: Theme.fs(36)
        lineHeightMode: Text.FixedHeight
        font.family: Theme.fontUi
        font.pixelSize: Theme.fs(30)
        font.weight: Theme.weight(550)
        font.letterSpacing: -0.015 * Theme.fs(30)
        Accessible.role: Accessible.Heading
    }
    component Sub: Text {
        width: parent ? parent.width : 0
        topPadding: Theme.u(10)
        color: page.soft
        wrapMode: Text.WordWrap
        lineHeight: Theme.fs(23)
        lineHeightMode: Text.FixedHeight
        font.family: Theme.fontUi
        font.pixelSize: Theme.fs(16)
    }
    component Caption: Text {
        leftPadding: Theme.u(4)
        topPadding: Theme.u(22)
        bottomPadding: Theme.u(10)
        color: page.label
        font.family: Theme.fontUi
        font.pixelSize: Theme.fs(14)
        font.weight: Theme.weight(550)
    }
    component Group: Column {
        width: parent ? parent.width : 0
        spacing: Theme.u(3)
    }
    component Gap: Item { width: 1; property real size: 0; height: Theme.u(size) }

    // Back (a bare chevron, top left) from Before you start to the practice.
    Item {
        z: 6
        x: Theme.u(10)
        y: Theme.u(44)
        width: Theme.u(44)
        height: width
        visible: page.i > 0 && page.cur !== "done" && !reveal.visible
        Accessible.role: Accessible.Button
        Accessible.name: qsTr("Back")
        SetupIcon { anchors.centerIn: parent; paths: page.icons.back; size: 22 }
        MouseArea { anchors.fill: parent; onClicked: { Fingerprint.haptic("toggle"); page.previous() } }
    }
    // The diamonds, 56 from the top.
    Row {
        z: 5
        y: Theme.u(56)
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: Theme.u(10)
        visible: page.dcur >= 0 && !reveal.visible
        Repeater {
            model: page.dsteps.length
            Rectangle {
                required property int index
                width: Theme.u(7)
                height: width
                radius: Theme.u(1.5)
                rotation: 45
                scale: index === page.dcur ? 1.3 : 1
                Behavior on scale { NumberAnimation { duration: Theme.ms(300) } }
                color: index === page.dcur ? "#8fb4ff" : index < page.dcur ? Qt.rgba(1, 1, 1, 0.7) : Qt.rgba(1, 1, 1, 0.18)
                Behavior on color { ColorAnimation { duration: Theme.ms(300) } }
            }
        }
    }

    // Hello: the W draws in, Hello turns through the languages.
    Screen {
        name: "hello"
        topPad: 60
        scrolls: false
        Item {
            width: parent.width
            height: parent.height - startCol.height
            Column {
                anchors.centerIn: parent
                spacing: Theme.u(34)
                SetupMark { anchors.horizontalCenter: parent.horizontalCenter; size: 120; draw: page.cur === "hello" }
                Item {
                    id: roll
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Theme.u(300)
                    height: Theme.u(64)
                    clip: true
                    readonly property var words: ["Hello", "Bonjour", "Hola", "Hallo", "Ciao", "Olá", "Hej", "Hello"]
                    property int hi: 0
                    // The last Hello is the first again, so the turn wraps
                    // without running back up the list.
                    Timer {
                        id: rollStart
                        interval: 2000
                        running: page.cur === "hello"
                        onTriggered: rollTick.start()
                    }
                    Timer {
                        id: rollTick
                        interval: 1600
                        repeat: true
                        running: false
                        onTriggered: {
                            if (roll.hi === 7) { rollY.enabled = false; roll.hi = 0; rollY.enabled = true }
                            roll.hi += 1
                        }
                    }
                    Column {
                        y: -Theme.u(64) * roll.hi
                        Behavior on y {
                            id: rollY
                            NumberAnimation { duration: Theme.ms(600); easing.type: Easing.Bezier; easing.bezierCurve: [0.6, 0, 0.2, 1, 1, 1] }
                        }
                        Repeater {
                            model: roll.words
                            Text {
                                required property string modelData
                                width: roll.width
                                height: Theme.u(64)
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                text: modelData
                                color: "#ffffff"
                                font.family: Theme.fontUi
                                font.pixelSize: Theme.fs(52)
                                font.weight: Theme.weight(300)
                                font.letterSpacing: -0.02 * Theme.fs(52)
                            }
                        }
                    }
                }
                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: langRow.width + Theme.u(28)
                    height: Theme.u(40)
                    radius: Theme.u(12)
                    color: "#1a1d23"
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Language, %1").arg(Device.languageName)
                    Row {
                        id: langRow
                        anchors.centerIn: parent
                        spacing: Theme.u(8)
                        SetupIcon { anchors.verticalCenter: parent.verticalCenter; paths: page.icons.globe; size: 18 }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: Device.languageName
                            color: "#ffffff"
                            font.family: Theme.fontUi
                            font.pixelSize: Theme.fs(15)
                            font.weight: Theme.weight(480)
                        }
                    }
                    MouseArea { anchors.fill: parent; onClicked: { Fingerprint.haptic("toggle"); page.sheet = "lang" } }
                }
            }
        }
        Column {
            id: startCol
            width: parent.width
            SetupButton { text: qsTr("Start"); onClicked: page.next() }
            Item {
                width: parent.width
                height: Theme.u(12) + Theme.u(48)
                Item {
                    anchors.left: parent.left
                    anchors.bottom: parent.bottom
                    width: sosRow.width + Theme.u(12)
                    height: Theme.u(48)
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Emergency call")
                    Row {
                        id: sosRow
                        anchors.centerIn: parent
                        spacing: Theme.u(8)
                        SetupIcon { anchors.verticalCenter: parent.verticalCenter; paths: page.icons.phone; size: 18 }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: qsTr("Emergency call")
                            color: "#ffffff"
                            font.family: Theme.fontUi
                            font.pixelSize: Theme.fs(15)
                            font.weight: Theme.weight(550)
                        }
                    }
                    MouseArea { anchors.fill: parent; onClicked: { Fingerprint.haptic("toggle"); page.sheet = "sos" } }
                }
                Rectangle {
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    width: Theme.u(48)
                    height: width
                    radius: Theme.u(14)
                    color: "#1a1d23"
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Accessibility")
                    SetupIcon { anchors.centerIn: parent; paths: page.icons.a11y; size: 22 }
                    MouseArea { anchors.fill: parent; onClicked: { Fingerprint.haptic("toggle"); page.sheet = "a11y" } }
                }
            }
        }
    }

    // Before you start.
    Screen {
        name: "terms"
        Title { text: qsTr("Before you start") }
        Gap { size: 24 }
        Column {
            width: parent.width
            spacing: Theme.u(18)
            Repeater {
                model: [qsTr("Wild OS is free, open-source software. You can use, study, change and share it."),
                        qsTr("We don't collect anything about you. Nothing leaves this phone unless you turn it on."),
                        qsTr("It comes with no warranty. Apps you install may have terms of their own.")]
                Row {
                    required property string modelData
                    width: parent.width
                    spacing: Theme.u(14)
                    Item {
                        width: Theme.u(8)
                        height: Theme.u(25)
                        Rectangle {
                            y: Theme.u(8)
                            width: Theme.u(8)
                            height: width
                            radius: Theme.u(2)
                            rotation: 45
                            color: "#8fb4ff"
                        }
                    }
                    Text {
                        width: parent.width - Theme.u(22)
                        text: modelData
                        color: Qt.rgba(1, 1, 1, 0.88)
                        wrapMode: Text.WordWrap
                        lineHeight: Theme.fs(25)
                        lineHeightMode: Text.FixedHeight
                        font.family: Theme.fontUi
                        font.pixelSize: Theme.fs(17)
                    }
                }
            }
        }
        Gap { size: 22 }
        Text {
            text: qsTr("Read the licence and privacy notice")
            color: "#b9cfff"
            font.family: Theme.fontUi
            font.pixelSize: Theme.fs(16)
            font.weight: Theme.weight(550)
            Accessible.role: Accessible.Link
            Accessible.name: text
            MouseArea {
                anchors.fill: parent
                anchors.margins: -Theme.u(10)
                onClicked: if (page.pageStack) page.pageStack.push(Qt.resolvedUrl("LegalPage.qml"))
            }
        }
        footer: [
            SetupButton { text: qsTr("Agree"); onClicked: page.next() },
            SetupButton { text: qsTr("Disagree"); primary: false; onClicked: page.sheet = "dis" }
        ]
    }

    // Get connected: the SIM, then Wi-Fi with a private address each.
    Screen {
        id: connect
        name: "connect"
        onHereChanged: if (here && Network.wifiEnabled) Network.scan()
        readonly property bool joined: Network.connectedSsid !== "" || Network.wiredConnected
        Title { text: qsTr("Get connected") }
        Sub { text: qsTr("Connect to Wi-Fi so your phone can check for updates and set the time.") }
        Gap { size: 20 }
        Rectangle {
            width: parent.width
            height: Theme.u(54)
            radius: Theme.u(14)
            color: "#121418"
            Row {
                anchors.left: parent.left
                anchors.leftMargin: Theme.u(18)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Theme.u(14)
                SetupIcon { anchors.verticalCenter: parent.verticalCenter; paths: page.icons.sim; size: 22; color: page.soft }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Mobile.simPresent ? qsTr("SIM card ready. You can use mobile data too.")
                                            : qsTr("No SIM card. You can add one any time.")
                    color: page.soft
                    font.family: Theme.fontUi
                    font.pixelSize: Theme.fs(15)
                }
            }
        }
        Caption { text: qsTr("Wi-Fi networks") }
        Text {
            visible: !Network.wifiAvailable || Network.networks.length === 0
            width: parent.width
            leftPadding: Theme.u(4)
            text: !Network.wifiAvailable ? qsTr("This phone has no Wi-Fi.")
                : Network.scanning ? qsTr("Looking for networks") : qsTr("No networks found")
            color: page.softer
            font.family: Theme.fontUi
            font.pixelSize: Theme.fs(15)
        }
        Group {
            Repeater {
                id: nets
                model: Network.networks.slice(0, 8)
                SetupRow {
                    id: net
                    required property var modelData
                    required property int index
                    readonly property bool busy: Network.connectingSsid === modelData.ssid
                    readonly property bool failed: Network.failedSsid === modelData.ssid && !busy
                    first: index === 0
                    last: index === nets.count - 1
                    minHeight: 62
                    title: modelData.ssid
                    subtitle: busy ? (Network.connectStage >= 2 ? qsTr("Getting IP address…") : qsTr("Connecting…"))
                            : modelData.active ? (connect.joined && Network.details(modelData.ssid).macPrivate
                                                  ? qsTr("Connected · private address %1").arg(Network.details(modelData.ssid).mac || "")
                                                  : qsTr("Connected"))
                            : failed ? Network.failedMessage : ""
                    subtitleColor: busy ? "#8fb4ff" : failed ? "#ff8f87" : page.softer
                    glyphSource: page.fan(modelData.strength)
                    glyphWidth: 20
                    glyphHeight: 15
                    glyphGap: 14
                    SetupIcon {
                        visible: net.modelData.secure
                        anchors.verticalCenter: parent.verticalCenter
                        paths: page.icons.lock
                        size: 16
                        color: Qt.rgba(232 / 255, 236 / 255, 248 / 255, 0.45)
                    }
                    SetupIcon {
                        visible: net.modelData.active && !net.busy
                        anchors.verticalCenter: parent.verticalCenter
                        paths: page.icons.check
                        stroke: 2.4
                        color: "#8fb4ff"
                    }
                    // Joining: a short bar runs along the foot of the row.
                    Item {
                        parent: net
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        height: Theme.u(2)
                        clip: true
                        visible: net.busy
                        Rectangle {
                            id: runBar
                            width: parent.width * 0.4
                            height: parent.height
                            radius: height / 2
                            color: "#8fb4ff"
                            property real p: 0
                            x: -width + p * (parent.width + width)
                            NumberAnimation on p {
                                running: net.busy && !Theme.reducedMotion
                                from: 0; to: 1; duration: 1100; loops: Animation.Infinite
                                easing.type: Easing.InOutQuad
                            }
                        }
                    }
                    onClicked: {
                        if (modelData.active) return
                        if (!modelData.secure || modelData.saved) Network.connectTo(modelData.ssid, "")
                        else { page.pick = modelData.ssid; page.pickEnterprise = modelData.security === "eap"; page.sheet = "pw" }
                    }
                }
            }
        }
        footer: [
            SetupButton { text: qsTr("Continue"); active: connect.joined; onClicked: { page.offline = false; page.next() } },
            SetupButton { text: qsTr("Set up offline"); primary: false; onClicked: page.sheet = "off" }
        ]
    }
    property string pick: ""
    property bool pickEnterprise: false

    // Updates: the Orbit ring while it checks, a tick when it is done.
    property int upPhase: 1
    property string upResult: ""
    property bool upWaiting: false
    function runUpdate() {
        upPhase = 1
        upResult = ""
        upWaiting = Updates.toolAvailable
        if (upWaiting) Updates.check()
        else upResult = "error"
        upMin.restart()
        upLimit.restart()
    }
    function upAdvance() {
        if (upPhase === 1 && upResult !== "" && !upMin.running) {
            upPhase = 2
            upDone.restart()
        }
    }
    Timer { id: upMin; interval: Theme.reducedMotion ? 600 : 2200; onTriggered: page.upAdvance() }
    Timer { id: upDone; interval: Theme.reducedMotion ? 0 : 1100; onTriggered: page.upPhase = 3 }
    Timer {
        id: upLimit
        interval: 30000
        onTriggered: if (page.upResult === "") { page.upWaiting = false; page.upResult = "error"; page.upAdvance() }
    }
    Connections {
        target: Updates
        function onChanged() {
            if (page.upWaiting && Updates.state !== "checking") {
                page.upWaiting = false
                page.upResult = Updates.checkStatus === "" ? "error" : Updates.checkStatus
                page.upAdvance()
            }
        }
    }
    // "2026.12.09.1815" reads as 9 December 2026.
    function released(v) {
        const m = /^(\d{4})\.(\d{2})\.(\d{2})/.exec(v || "")
        if (!m) return ""
        return Qt.locale().toString(new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3])), "d MMMM yyyy")
    }
    Screen {
        name: "update"
        scrolls: false
        Item {
            width: parent.width
            height: parent.height
            Column {
                anchors.centerIn: parent
                width: parent.width
                spacing: Theme.u(26)
                SetupOrbit {
                    anchors.horizontalCenter: parent.horizontalCenter
                    phase: page.upPhase
                    success: page.upResult !== "error"
                    Accessible.role: Accessible.Graphic
                    Accessible.name: upTitle.text
                }
                Column {
                    width: parent.width
                    Title {
                        id: upTitle
                        horizontalAlignment: Text.AlignHCenter
                        text: page.upPhase < 3 ? qsTr("Checking for updates")
                            : page.upResult === "up-to-date" ? qsTr("You're up to date")
                            : page.upResult === "available" ? qsTr("An update is ready")
                            : qsTr("Couldn't check for updates")
                    }
                    Sub {
                        horizontalAlignment: Text.AlignHCenter
                        font.features: ({ "tnum": 1 })
                        text: page.upPhase < 3 ? qsTr("This only takes a moment")
                            : page.upResult === "up-to-date"
                              ? (page.released(Updates.installedVersion) !== ""
                                 ? qsTr("%1. Released %2.").arg(Updates.installedName).arg(page.released(Updates.installedVersion))
                                 : Updates.installedName + ".")
                            : page.upResult === "available" ? qsTr("You can install it from Settings once you're set up.")
                            : qsTr("You can check again in Settings.")
                    }
                }
            }
        }
        footer: SetupButton { text: qsTr("Continue"); active: page.upPhase === 3; onClicked: page.next() }
    }

    // Your choices: what shares data starts off; updates and the clock on.
    property bool loc: false
    property bool scan: false
    property bool crash: false
    property bool autoUp: true
    property bool autoTime: true
    function applyChoices() {
        Style.locationAllowed = loc
        if (scan !== Protection.networkLocation) Protection.set("netloc", scan)
        shellConf.setValue("privacy/crashReports", crash)
        Updates.night = autoUp
        Sys.start("timedatectl", ["set-ntp", autoTime ? "true" : "false"], () => {})
        // A fresh phone is on UTC. The zone comes from the mobile network or
        // the Wi-Fi country, else the language picked on the first screen
        // (only when picked: the default says nothing about where you are).
        Sys.start("/usr/libexec/wild-settings/wild-timezone",
                  ["apply", "--locale", langPicked ? Device.formats : ""], () => {})
    }
    Screen {
        name: "privacy"
        Title { text: qsTr("Your choices") }
        Sub { text: qsTr("Everything that shares data starts switched off. Change any of these later in Settings.") }
        Gap { size: 22 }
        Group {
            SetupRow {
                first: true
                iconPaths: page.icons.location
                title: qsTr("Location")
                subtitle: qsTr("Apps ask when they need it")
                SetupSwitch { on: page.loc }
                onClicked: page.loc = !page.loc
            }
            SetupRow {
                iconPaths: page.icons.scan
                title: qsTr("Nearby scanning")
                subtitle: qsTr("Wi-Fi and Bluetooth, for location")
                SetupSwitch { on: page.scan }
                onClicked: page.scan = !page.scan
            }
            SetupRow {
                last: true
                iconPaths: page.icons.crash
                title: qsTr("Crash reports")
                subtitle: qsTr("You review each one first")
                SetupSwitch { on: page.crash }
                onClicked: page.crash = !page.crash
            }
        }
        Gap { size: 12 }
        Group {
            SetupRow {
                first: true
                iconPaths: page.icons.update
                title: qsTr("Automatic updates")
                subtitle: qsTr("On Wi-Fi, while charging")
                SetupSwitch { on: page.autoUp }
                onClicked: page.autoUp = !page.autoUp
            }
            SetupRow {
                last: true
                iconPaths: page.icons.clock
                title: qsTr("Set time automatically")
                subtitle: qsTr("From the network")
                SetupSwitch { on: page.autoTime }
                onClicked: page.autoTime = !page.autoTime
            }
        }
        footer: SetupButton { text: qsTr("Continue"); onClicked: { page.applyChoices(); page.next() } }
    }

    // Add a fingerprint: the ring fills and the print colours in from the
    // bottom with each touch. Enrolling asks for the PIN first, as Settings
    // does.
    property string fpState: "idle"
    property bool fpNeedPin: false
    readonly property real fpProgress: fpState === "done" ? 1 : fpState === "enrol" ? Fingerprint.progress : 0
    Connections {
        target: Fingerprint
        function onEnrollStatus(what) {
            if (page.fpState !== "enrol") return
            Fingerprint.haptic(what === "passed" ? "toggle" : "error")
        }
        function onEnrollFinished(ok, why, finger) {
            if (page.fpState !== "enrol") return
            Fingerprint.haptic(ok ? "success" : "error")
            page.fpState = ok ? "done" : "failed"
        }
    }
    Screen {
        name: "finger"
        scrolls: false
        onHereChanged: if (!here && Fingerprint.enrolling) { Fingerprint.cancel(); page.fpState = "idle" }
        Column {
            width: parent.width
            height: parent.height
            Title { id: fpTitle; text: qsTr("Add a fingerprint") }
            Sub { id: fpSub; text: qsTr("Unlock with a touch of the sensor near the bottom of the screen. Your PIN still works too.") }
            Item {
                width: parent.width
                height: parent.height - fpTitle.height - fpSub.height - fpMsg.height
                Item {
                    anchors.centerIn: parent
                    width: Theme.u(168)
                    height: width
                    Canvas {
                        anchors.fill: parent
                        property real p: page.fpProgress
                        Behavior on p { NumberAnimation { duration: Theme.ms(350); easing.type: Easing.InOutQuad } }
                        onPChanged: requestPaint()
                        onPaint: {
                            const c = getContext("2d")
                            c.reset()
                            c.scale(width / 168, height / 168)
                            c.lineWidth = 3
                            c.lineCap = "round"
                            c.strokeStyle = Qt.rgba(1, 1, 1, 0.08)
                            c.beginPath(); c.arc(84, 84, 80, 0, 2 * Math.PI); c.stroke()
                            if (p > 0) {
                                c.strokeStyle = "#8fb4ff"
                                c.beginPath(); c.arc(84, 84, 80, -Math.PI / 2, -Math.PI / 2 + 2 * Math.PI * p); c.stroke()
                            }
                        }
                    }
                    Image {
                        id: printBase
                        anchors.centerIn: parent
                        width: Theme.u(112)
                        height: width
                        sourceSize: Qt.size(width * 2, height * 2)
                        source: page.print("rgba(255,255,255,0.16)")
                    }
                    // The coloured print, shown from the bottom up: the
                    // board's clip from y 44 up to y 5 of its 48 box.
                    Item {
                        id: printClip
                        anchors.left: printBase.left
                        anchors.right: printBase.right
                        anchors.bottom: printBase.bottom
                        property real clipTop: 44 - 39 * page.fpProgress
                        Behavior on clipTop { NumberAnimation { duration: Theme.ms(350); easing.type: Easing.InOutQuad } }
                        height: printBase.height * (48 - clipTop) / 48
                        clip: true
                        Image {
                            anchors.bottom: parent.bottom
                            width: printBase.width
                            height: printBase.height
                            sourceSize: Qt.size(width * 2, height * 2)
                            source: page.print("url(#g)")
                        }
                    }
                }
            }
            Text {
                id: fpMsg
                width: parent.width
                height: Theme.u(22)
                horizontalAlignment: Text.AlignHCenter
                text: page.fpState === "done" ? qsTr("Fingerprint added")
                    : page.fpState === "failed" ? qsTr("That didn't work. Try again.")
                    : page.fpState === "enrol" && page.fpProgress > 0 ? qsTr("Lift and touch again")
                    : page.fpState === "enrol" ? qsTr("Touch the sensor") : ""
                color: page.soft
                font.family: Theme.fontUi
                font.pixelSize: Theme.fs(16)
                Accessible.role: Accessible.StaticText
                Accessible.name: text
            }
        }
        footer: [
            SetupButton {
                text: page.fpState === "done" ? qsTr("Continue") : page.fpState === "enrol" ? qsTr("Touch the sensor") : qsTr("Set up")
                onClicked: {
                    if (page.fpState === "done") page.next()
                    else if (page.fpState !== "enrol") page.fpNeedPin = true
                }
            },
            SetupButton {
                text: page.fpState === "done" ? qsTr("Add another later") : qsTr("Not now")
                primary: false
                onClicked: {
                    if (Fingerprint.enrolling) Fingerprint.cancel()
                    if (page.fpState !== "done") page.fpState = "idle"
                    page.next()
                }
            }
        ]
    }
    PinSheet {
        z: 25
        open: page.fpNeedPin
        reason: qsTr("Enter your PIN to add a fingerprint.")
        onUnlocked: {
            page.fpNeedPin = false
            page.fpState = "enrol"
            Fingerprint.enroll()
        }
        onClosed: page.fpNeedPin = false
    }
    // The board's fingerprint glyph (48 unit box), filled grey or in the
    // brand gradient.
    function print(fill) {
        return "data:image/svg+xml;utf8," + encodeURIComponent(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48"><defs><linearGradient id="g" gradientUnits="userSpaceOnUse" x1="0" y1="5" x2="0" y2="44">'
            + '<stop offset="0" stop-color="#b4caff"/><stop offset="0.5" stop-color="#7d97ec"/><stop offset="1" stop-color="#f0a3ae"/></linearGradient></defs>'
            + '<path fill="' + fill + '" d="M14.9 9.82c2.39-1.46 5.8-2.23 9.36-2.11 3.55.11 7.1 1.12 9.76 3.05a1.25 1.25 0 1 0 1.46-2.02c-3.16-2.3-7.22-3.4-11.14-3.53-3.91-.13-7.84.7-10.74 2.47a1.25 1.25 0 1 0 1.3 2.14ZM25.4 11a1.25 1.25 0 1 0-.3 2.48c7.83.93 12.93 6.97 14.42 15.48a1.25 1.25 0 0 0 2.46-.44c-1.62-9.25-7.35-16.43-16.58-17.52Zm-6.7 10.07c-3.82 3.06-6 9.68-1.83 18.12a1.25 1.25 0 0 1-2.24 1.1c-4.58-9.26-2.42-17.23 2.5-21.17a11.03 11.03 0 0 1 8.63-2.37c3.12.49 6.15 2.37 8.52 5.78a1.25 1.25 0 1 1-2.06 1.42c-2.03-2.93-4.49-4.36-6.84-4.73a8.53 8.53 0 0 0-6.68 1.85Zm4.67 20.12c-2.56-5.18-3.34-9.55-2.87-12.44a4.98 4.98 0 0 1 1.4-3 3.4 3.4 0 0 1 2.73-.77c1.63.16 2.38.7 2.85 1.33.55.74.83 1.77 1.16 3.24l.1.45c.6 2.78 1.4 6.46 5.28 9.25a1.25 1.25 0 1 0 1.46-2.02c-3.09-2.23-3.7-5.05-4.32-7.86l-.08-.36c-.31-1.4-.68-2.96-1.58-4.18-.98-1.33-2.46-2.13-4.63-2.33a5.9 5.9 0 0 0-4.64 1.4 7.44 7.44 0 0 0-2.2 4.46c-.58 3.6.42 8.52 3.1 13.93a1.25 1.25 0 0 0 2.24-1.1ZM11.7 10.92c.45.52.4 1.31-.11 1.77a17.45 17.45 0 0 0-3.75 4.68 1.25 1.25 0 1 1-2.16-1.24 19.93 19.93 0 0 1 4.25-5.32c.52-.45 1.31-.4 1.77.11Zm24.55 17.64a1.25 1.25 0 0 0-2.48.38 9.92 9.92 0 0 0 4.26 6.82 1.25 1.25 0 1 0 1.46-2.02 7.43 7.43 0 0 1-3.24-5.18Zm-12.08-.06c.69-.05 1.29.47 1.34 1.16.3 4.07 1.8 7.52 4.2 10.27a1.25 1.25 0 1 1-1.9 1.64A19.75 19.75 0 0 1 23 29.84a1.25 1.25 0 0 1 1.16-1.34Zm-3.93-14.6a1.25 1.25 0 0 0-.96-2.3C10.29 15.37 5.82 23.8 7 33.9a1.25 1.25 0 1 0 2.48-.3c-1.07-9.1 2.9-16.4 10.74-19.7Z"/></svg>')
    }

    // Make it yours: wallpaper (the accent follows it), font and theme, all
    // live.
    readonly property var walls: ["ember", "lagoon", "iris", "meadow"]
    readonly property var accents: ({ ember: "#f0b08f", lagoon: "#8fd3d0", iris: "#b9b0ff", meadow: "#a8d39a" })
    property string wall: walls.indexOf(Style.wallpaper) >= 0 ? Style.wallpaper : "ember"
    readonly property string fontKey: styleConf.revision >= 0 && styleConf.value("font", "albert") === "atkinson" ? "atkinson" : "albert"
    readonly property string fontFamily: fontKey === "atkinson" ? "Atkinson Hyperlegible" : "Albert Sans"
    function setWall(k) {
        wall = k
        Style.apply({ wallpaper: k, accent: accents[k] })
    }
    Screen {
        name: "look"
        onHereChanged: if (here && page.walls.indexOf(Style.wallpaper) < 0) page.setWall("ember")
        Title { text: qsTr("Make it yours") }
        Gap { size: 20 }
        Row {
            width: parent.width
            spacing: Theme.u(14)
            Item {
                width: Theme.u(132)
                height: Theme.u(250)
                Rectangle { anchors.fill: parent; radius: Theme.u(22); color: "#1a1d23" }
                RoundedImage {
                    anchors.fill: parent
                    radius: Theme.u(22)
                    source: Wallpapers.source(page.wall)
                    sourceSize: Qt.size(width * 2, height * 2)
                    fillMode: Image.PreserveAspectCrop
                    Accessible.role: Accessible.Graphic
                    Accessible.name: qsTr("Preview")
                }
                Text {
                    id: previewClock
                    property date now: new Date()
                    // The preview's clock keeps time while the page is up;
                    // read once, it showed the minute setup started.
                    Timer {
                        interval: 5000
                        repeat: true
                        running: page.cur === "look"
                        triggeredOnStart: true
                        onTriggered: previewClock.now = new Date()
                    }
                    y: Theme.u(34)
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: Qt.formatTime(now, "hh:mm")
                    color: "#ffffff"
                    font.family: page.fontFamily
                    font.pixelSize: Theme.fs(34)
                    font.weight: Theme.weight(300)
                }
                Row {
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: Theme.u(16)
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: (parent.width - Theme.u(28) - 4 * Theme.u(22)) / 3
                    Repeater {
                        model: 4
                        Rectangle { width: Theme.u(22); height: width; radius: Theme.u(7); color: Qt.rgba(1, 1, 1, 0.85) }
                    }
                }
            }
            Column {
                width: parent.width - Theme.u(146)
                spacing: Theme.u(10)
                Text {
                    text: qsTr("Wallpaper")
                    color: page.label
                    font.family: Theme.fontUi
                    font.pixelSize: Theme.fs(14)
                    font.weight: Theme.weight(550)
                }
                Grid {
                    columns: 2
                    spacing: Theme.u(8)
                    Repeater {
                        model: page.walls
                        Rectangle {
                            required property string modelData
                            width: (parent.parent.width - Theme.u(8)) / 2
                            height: Theme.u(72)
                            radius: Theme.u(12)
                            color: page.wall === modelData ? "#ffffff" : "transparent"
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("%1 wallpaper").arg(Wallpapers.names[modelData])
                            RoundedImage {
                                anchors.fill: parent
                                anchors.margins: Theme.u(3)
                                radius: Theme.u(9)
                                source: Wallpapers.source(parent.modelData)
                                sourceSize: Qt.size(width * 2, height * 2)
                                fillMode: Image.PreserveAspectCrop
                            }
                            MouseArea { anchors.fill: parent; onClicked: { Fingerprint.haptic("toggle"); page.setWall(parent.modelData) } }
                        }
                    }
                }
                Row {
                    spacing: Theme.u(8)
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Theme.u(10)
                        height: width
                        radius: Theme.u(3)
                        color: page.accents[page.wall]
                    }
                    Text {
                        text: qsTr("Accent follows the wallpaper")
                        color: page.label
                        font.family: Theme.fontUi
                        font.pixelSize: Theme.fs(13)
                    }
                }
            }
        }
        Caption { text: qsTr("Font") }
        Grid {
            columns: 2
            spacing: Theme.u(8)
            width: parent.width
            Repeater {
                model: [["albert", "Albert Sans", 480], ["atkinson", "Atkinson Hyperlegible", 400]]
                Rectangle {
                    required property var modelData
                    width: (parent.width - Theme.u(8)) / 2
                    height: Theme.u(96)
                    radius: Theme.u(14)
                    color: "#1a1d23"
                    border.width: page.fontKey === modelData[0] ? Theme.u(2) : 0
                    border.color: "#8fb4ff"
                    Accessible.role: Accessible.Button
                    Accessible.name: modelData[1]
                    Column {
                        anchors.centerIn: parent
                        spacing: Theme.u(4)
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "Aa"
                            color: "#ffffff"
                            height: Theme.fs(40)
                            verticalAlignment: Text.AlignVCenter
                            font.family: parent.parent.modelData[1]
                            font.pixelSize: Theme.fs(34)
                            font.weight: parent.parent.modelData[2]
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: parent.parent.modelData[1]
                            color: "#ffffff"
                            font.family: Theme.fontUi
                            font.pixelSize: Theme.fs(14)
                            font.weight: Theme.weight(550)
                        }
                    }
                    MouseArea { anchors.fill: parent; onClicked: { Fingerprint.haptic("toggle"); styleConf.setValue("font", parent.modelData[0]) } }
                }
            }
        }
        Caption { text: qsTr("Theme") }
        Rectangle {
            width: parent.width
            height: Theme.u(48)
            radius: Theme.u(14)
            color: "#1a1d23"
            Row {
                anchors.fill: parent
                anchors.margins: Theme.u(3)
                spacing: Theme.u(3)
                Repeater {
                    model: [["dark", qsTr("Dark")], ["light", qsTr("Light")], ["auto", qsTr("Auto")]]
                    Rectangle {
                        required property var modelData
                        readonly property bool chosen: Style.appearance === modelData[0]
                        width: (parent.width - 2 * Theme.u(3)) / 3
                        height: Theme.u(42)
                        radius: Theme.u(11)
                        color: chosen ? "#2d3038" : "transparent"
                        Accessible.role: Accessible.Button
                        Accessible.name: modelData[1]
                        Accessible.checked: chosen
                        Text {
                            anchors.centerIn: parent
                            text: parent.modelData[1]
                            color: parent.chosen ? "#ffffff" : Qt.rgba(232 / 255, 236 / 255, 248 / 255, 0.65)
                            font.family: Theme.fontUi
                            font.pixelSize: Theme.fs(15)
                            font.weight: Theme.weight(550)
                        }
                        MouseArea { anchors.fill: parent; onClicked: { Fingerprint.haptic("toggle"); Style.setAppearance(parent.modelData[0]) } }
                    }
                }
            }
        }
        footer: SetupButton { text: qsTr("Continue"); onClicked: page.next() }
    }

    // Getting around: gestures or the three buttons.
    readonly property string navm: styleConf.revision >= 0 && styleConf.value("gestures/navigation", "gestures") === "buttons" ? "b" : "g"
    Screen {
        name: "nav"
        Title { text: qsTr("Getting around") }
        Sub { text: qsTr("Choose how you go home, back and between apps.") }
        Gap { size: 22 }
        Row {
            width: parent.width
            spacing: Theme.u(10)
            Repeater {
                model: [["g", qsTr("Gestures"), qsTr("Swipe from the edges")], ["b", qsTr("Buttons"), qsTr("Back, home, recent apps")]]
                Rectangle {
                    id: card
                    required property var modelData
                    width: (parent.width - Theme.u(10)) / 2
                    height: cardCol.height + Theme.u(22)
                    radius: Theme.u(16)
                    color: "#1a1d23"
                    border.width: page.navm === modelData[0] ? Theme.u(2) : 0
                    border.color: "#8fb4ff"
                    Accessible.role: Accessible.Button
                    Accessible.name: modelData[1]
                    Accessible.checked: page.navm === modelData[0]
                    Column {
                        id: cardCol
                        x: Theme.u(8)
                        y: Theme.u(8)
                        width: parent.width - Theme.u(16)
                        spacing: Theme.u(4)
                        Rectangle {
                            width: parent.width
                            height: Theme.u(130)
                            radius: Theme.u(12)
                            color: "#0c0e12"
                            Rectangle {
                                visible: card.modelData[0] === "g"
                                anchors.horizontalCenter: parent.horizontalCenter
                                anchors.bottom: parent.bottom
                                anchors.bottomMargin: Theme.u(14) + Theme.u(2)
                                width: Theme.u(64)
                                height: Theme.u(5)
                                radius: Theme.u(3)
                                color: "#ffffff"
                            }
                            Row {
                                visible: card.modelData[0] === "b"
                                anchors.horizontalCenter: parent.horizontalCenter
                                anchors.bottom: parent.bottom
                                anchors.bottomMargin: Theme.u(14)
                                spacing: Theme.u(22)
                                SetupIcon { anchors.verticalCenter: parent.verticalCenter; paths: page.icons.back; size: 18 }
                                Rectangle {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: Theme.u(14); height: width; radius: Theme.u(4)
                                    color: "transparent"; border.width: Theme.u(2); border.color: "#ffffff"
                                }
                                Rectangle {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: Theme.u(14); height: width; radius: Theme.u(3)
                                    color: "transparent"; border.width: Theme.u(2); border.color: "#ffffff"
                                }
                            }
                        }
                        Item { width: 1; height: Theme.u(4) }
                        Text {
                            text: card.modelData[1]
                            color: "#ffffff"
                            font.family: Theme.fontUi
                            font.pixelSize: Theme.fs(17)
                            font.weight: Theme.weight(550)
                        }
                        Text {
                            width: parent.width
                            text: card.modelData[2]
                            color: page.softer
                            wrapMode: Text.WordWrap
                            font.family: Theme.fontUi
                            font.pixelSize: Theme.fs(14)
                        }
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            Fingerprint.haptic("toggle")
                            styleConf.setValue("gestures/navigation", card.modelData[0] === "b" ? "buttons" : "gestures")
                        }
                    }
                }
            }
        }
        footer: SetupButton {
            text: page.navm === "g" ? qsTr("Try it") : qsTr("Continue")
            onClicked: page.go(page.navm === "g" ? "practice" : "done")
        }
    }

    // The practice: Go home, Go back, Recent apps, each tried once.
    property int pr: 0
    property bool prOk: false
    readonly property var lessons: [[qsTr("Go home"), qsTr("Swipe up from the bottom edge")],
                                    [qsTr("Go back"), qsTr("Swipe in from the left or right edge")],
                                    [qsTr("Recent apps"), qsTr("Swipe up and hold for a moment")]]
    function tried() {
        if (prOk) return
        prOk = true
        Fingerprint.haptic("success")
        prNext.restart()
    }
    Timer {
        id: prNext
        interval: 700
        onTriggered: {
            const p = page.pr + 1
            page.prOk = false
            if (p >= 3) { page.pr = 0; page.go("done") } else page.pr = p
        }
    }
    Screen {
        name: "practice"
        scrolls: false
        Column {
            id: prHead
            width: parent.width
            Title { text: page.lessons[Math.min(page.pr, 2)][0] }
            Sub { text: page.lessons[Math.min(page.pr, 2)][1] }
            Gap { size: 18 }
            Row {
                width: parent.width
                spacing: Theme.u(6)
                Repeater {
                    model: 3
                    Rectangle {
                        required property int index
                        width: (parent.width - Theme.u(12)) / 3
                        height: Theme.u(4)
                        radius: Theme.u(2)
                        color: index < page.pr ? "#8fb4ff" : index === page.pr ? Qt.rgba(1, 1, 1, 0.5) : Qt.rgba(1, 1, 1, 0.15)
                        Behavior on color { ColorAnimation { duration: Theme.ms(300) } }
                    }
                }
            }
            Gap { size: 22 }
        }
        Rectangle {
            id: pad
            width: parent.width
            height: parent.height - prHead.height
            radius: Theme.u(22)
            color: "#121418"
            clip: true
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Try the gesture")
            // The arrow shows the move: up, in from the side, up and hold.
            SetupIcon {
                id: arrow
                paths: page.icons.up
                size: 30
                stroke: 2.2
                color: "#8fb4ff"
                property real t: 0
                readonly property int kind: Math.min(page.pr, 2)
                x: kind === 1 ? Theme.u(30) : (pad.width - width) / 2
                y: kind === 1 ? pad.height * 0.45 : pad.height - Theme.u(40) - height
                NumberAnimation on t {
                    running: page.cur === "practice" && !Theme.reducedMotion
                    from: 0; to: 1; loops: Animation.Infinite
                    duration: arrow.kind === 2 ? 1800 : 1600
                    easing.type: Easing.InOutQuad
                }
                function lerp(a, b, u) { return a + (b - a) * u }
                opacity: kind === 2 ? (t < 0.4 ? t / 0.4 : t < 0.7 ? 1 : 1 - (t - 0.7) / 0.3)
                                    : (t < 0.3 ? t / 0.3 : 1 - (t - 0.3) / 0.7)
                rotation: kind === 1 ? 90 : 0
                transform: Translate {
                    x: arrow.kind === 1 ? Theme.u(arrow.lerp(-140, 20, arrow.t)) : 0
                    y: arrow.kind === 0 ? Theme.u(arrow.lerp(60, -120, arrow.t))
                     : arrow.kind === 2 ? Theme.u(arrow.t < 0.4 ? arrow.lerp(60, -30, arrow.t / 0.4) : -30) : 0
                }
            }
            Text {
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Theme.u(16)
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: qsTr("Tap here to try it")
                color: Qt.rgba(232 / 255, 236 / 255, 248 / 255, 0.55)
                font.family: Theme.fontUi
                font.pixelSize: Theme.fs(14)
            }
            Rectangle {
                visible: page.prOk
                anchors.centerIn: parent
                width: Theme.u(60)
                height: width
                radius: Theme.u(16)
                color: "#8fb4ff"
                scale: visible ? 1 : 0.3
                Behavior on scale { NumberAnimation { duration: Theme.ms(350); easing.type: Easing.OutBack; easing.overshoot: 2.2 } }
                SetupIcon { anchors.centerIn: parent; paths: page.icons.check; stroke: 2.4; color: "#13161b" }
            }
            // A tap counts, as the board says; so does the move itself made
            // inside the pad.
            TapHandler { onTapped: page.tried() }
            DragHandler {
                target: null
                property real dx: 0
                property real dy: 0
                property real heldAt: 0
                onActiveChanged: {
                    if (active) { dx = 0; dy = 0; heldAt = 0; return }
                    if (page.pr === 0 && dy < -Theme.u(80)) page.tried()
                    else if (page.pr === 1 && Math.abs(dx) > Theme.u(80)) page.tried()
                    else if (page.pr === 2 && dy < -Theme.u(50) && heldAt > 0 && Date.now() - heldAt > 350) page.tried()
                }
                onTranslationChanged: {
                    if (!active) return
                    dx = translation.x
                    dy = translation.y
                    if (page.pr === 2 && dy < -Theme.u(50) && heldAt === 0) heldAt = Date.now()
                }
            }
        }
        footer: SetupButton { text: qsTr("Skip"); primary: false; onClicked: { page.pr = 0; page.prOk = false; page.go("done") } }
    }

    // You're all set, and home through the W.
    Screen {
        name: "done"
        topPad: 60
        scrolls: false
        Item {
            width: parent.width
            height: parent.height
            Column {
                anchors.centerIn: parent
                width: parent.width
                SetupMark { anchors.horizontalCenter: parent.horizontalCenter; size: 96 }
                Gap { size: 30 }
                Title { horizontalAlignment: Text.AlignHCenter; text: qsTr("You're all set") }
                Sub { horizontalAlignment: Text.AlignHCenter; text: qsTr("Your phone is ready.") }
            }
        }
        footer: SetupButton { text: qsTr("Go to home screen"); onClicked: page.finish() }
    }

    function finish() {
        Style.setWelcomeDone()
        if (Theme.reducedMotion) leave.start()
        else reveal.start()
    }
    SetupReveal {
        id: reveal
        wallpaper: page.wall
        onFinished: leave.start()
    }
    // Home is under the window: once the wallpaper has settled the window
    // fades and the real one, icons and all, is there.
    SequentialAnimation {
        id: leave
        // As one layer, so the steps under the wallpaper never show through.
        ScriptAction { script: page.layer.enabled = true }
        NumberAnimation { target: page; property: "opacity"; to: 0; duration: 200 }
        ScriptAction { script: Qt.quit() }
    }

    // The sheets.
    // The language in use first: a phone can have dozens. Read once as the
    // sheet opens: Device.languages asks localectl, and reading it again on
    // every language change would loop.
    property var langList: []
    property bool langPicked: false
    SetupSheet {
        title: qsTr("Language")
        open: page.sheet === "lang"
        onOpenChanged: if (open) {
            const now = Device.language.split(".")[0]
            const all = Device.languages
            page.langList = all.filter(l => l.id.split(".")[0] === now).concat(all.filter(l => l.id.split(".")[0] !== now))
        }
        onDismissed: page.sheet = ""
        Group {
            Repeater {
                id: langs
                model: page.langList
                SetupRow {
                    required property var modelData
                    required property int index
                    first: index === 0
                    last: index === langs.count - 1
                    minHeight: 54
                    title: modelData.name
                    SetupIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        paths: page.icons.check
                        stroke: 2.4
                        color: "#8fb4ff"
                        opacity: modelData.id.split(".")[0] === Device.language.split(".")[0] ? 1 : 0
                    }
                    onClicked: { Device.setLanguage(modelData.id); page.langPicked = true; page.sheet = "" }
                }
            }
        }
    }

    readonly property bool mag: styleConf.revision >= 0 && styleConf.boolValue("a11y/magnifier", false)
    readonly property bool bold: styleConf.revision >= 0 && styleConf.boolValue("a11y/boldText", false)
    readonly property bool rmo: styleConf.revision >= 0 && styleConf.boolValue("a11y/reduceMotion", false)
    readonly property int ts: Math.round(Style.textScale * 100)
    readonly property int ds: Math.round((styleConf.revision >= 0 ? Number(styleConf.value("displayScale", 1)) || 1 : 1) * 100)
    function setReduceMotion(on) {
        Sys.setGsetting("org.gnome.desktop.interface", "enable-animations", on ? "false" : "true")
        styleConf.setValue("a11y/reduceMotion", on)
    }
    component Stepper: Row {
        property string value
        signal down()
        signal up()
        spacing: Theme.u(6)
        Repeater {
            model: 3
            Item {
                required property int index
                width: index === 1 ? Theme.u(44) : Theme.u(36)
                height: Theme.u(36)
                Rectangle {
                    visible: parent.index !== 1
                    anchors.fill: parent
                    radius: Theme.u(10)
                    color: "#2a2e36"
                }
                Text {
                    anchors.centerIn: parent
                    text: parent.index === 0 ? "−" : parent.index === 2 ? "+" : parent.parent.value
                    color: "#ffffff"
                    font.family: Theme.fontUi
                    font.pixelSize: Theme.fs(parent.index === 1 ? 15 : 20)
                    font.features: ({ "tnum": 1 })
                }
                Accessible.role: index === 1 ? Accessible.StaticText : Accessible.Button
                MouseArea {
                    anchors.fill: parent
                    enabled: parent.index !== 1
                    onClicked: {
                        Fingerprint.haptic("toggle")
                        if (parent.index === 0) parent.parent.down(); else parent.parent.up()
                    }
                }
            }
        }
    }
    SetupSheet {
        title: qsTr("Accessibility")
        body: qsTr("Changes apply straight away. You can find these later in Settings.")
        bodySmall: true
        open: page.sheet === "a11y"
        onDismissed: page.sheet = ""
        Group {
            SetupRow {
                first: true
                iconPaths: page.icons.mag
                title: qsTr("Magnification")
                subtitle: qsTr("Triple-tap the screen to zoom")
                SetupSwitch { on: page.mag }
                onClicked: styleConf.setValue("a11y/magnifier", !page.mag)
            }
            SetupRow {
                iconPaths: page.icons.text
                title: qsTr("Text size")
                minHeight: 62
                tappable: false
                Stepper {
                    value: page.ts + "%"
                    onDown: Style.setTextScale(Math.max(85, page.ts - 15) / 100)
                    onUp: Style.setTextScale(Math.min(130, page.ts + 15) / 100)
                }
            }
            SetupRow {
                iconPaths: page.icons.display
                title: qsTr("Display size")
                minHeight: 62
                tappable: false
                Stepper {
                    value: page.ds + "%"
                    onDown: styleConf.setValue("displayScale", Math.max(90, page.ds - 5) / 100)
                    onUp: styleConf.setValue("displayScale", Math.min(115, page.ds + 5) / 100)
                }
            }
            SetupRow {
                iconPaths: page.icons.bold
                title: qsTr("Bold text")
                subtitle: qsTr("Heavier text everywhere")
                SetupSwitch { on: page.bold }
                onClicked: styleConf.setValue("a11y/boldText", !page.bold)
            }
            SetupRow {
                last: true
                iconPaths: page.icons.motion
                title: qsTr("Reduce motion")
                subtitle: qsTr("Fewer moving effects")
                SetupSwitch { on: page.rmo }
                onClicked: page.setReduceMotion(!page.rmo)
            }
        }
        SetupButton { text: qsTr("Done"); onClicked: page.sheet = "" }
    }
    SetupSheet {
        title: qsTr("Emergency call")
        open: page.sheet === "sos"
        onDismissed: page.sheet = ""
        Rectangle {
            width: parent.width
            height: Theme.u(64)
            radius: Theme.u(14)
            color: "#1a1d23"
            Text {
                anchors.centerIn: parent
                text: "112"
                color: "#ffffff"
                font.family: Theme.fontUi
                font.pixelSize: Theme.fs(30)
                font.weight: Theme.weight(300)
                font.letterSpacing: 0.06 * Theme.fs(30)
            }
        }
        SetupButton {
            text: qsTr("Call")
            fill: "#e5484d"
            ink: "#ffffff"
            iconPaths: page.icons.phone
            onClicked: { Qt.openUrlExternally("tel:112"); page.sheet = "" }
        }
        SetupButton { text: qsTr("Cancel"); primary: false; onClicked: page.sheet = "" }
    }
    SetupSheet {
        title: qsTr("You need to agree to use Wild OS")
        body: qsTr("The licence is what lets you use and share Wild OS. If you’d rather not, you can turn the phone off now.")
        open: page.sheet === "dis"
        onDismissed: page.sheet = ""
        SetupButton { text: qsTr("Review again"); onClicked: page.sheet = "" }
        SetupButton { text: qsTr("Turn off"); primary: false; onClicked: Sys.start("systemctl", ["poweroff"], () => {}) }
    }
    SetupSheet {
        title: page.pick
        body: page.pickEnterprise ? qsTr("This network signs in with an account. Join it after setup, in Settings, Wi-Fi.") : ""
        open: page.sheet === "pw"
        onDismissed: { pw.text = ""; page.sheet = "" }
        onOpenChanged: if (open && !page.pickEnterprise) pw.forceActiveFocus()
        Rectangle {
            visible: !page.pickEnterprise
            width: parent.width
            height: Theme.u(54)
            radius: Theme.u(14)
            color: "#1a1d23"
            TextInput {
                id: pw
                anchors.fill: parent
                anchors.leftMargin: Theme.u(16)
                anchors.rightMargin: Theme.u(16)
                verticalAlignment: TextInput.AlignVCenter
                echoMode: TextInput.Password
                color: "#ffffff"
                selectionColor: "#8fb4ff"
                font.family: Theme.fontUi
                font.pixelSize: Theme.fs(17)
                font.letterSpacing: 0.1 * Theme.fs(17)
                inputMethodHints: Qt.ImhHiddenText | Qt.ImhSensitiveData | Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                Accessible.role: Accessible.EditableText
                Accessible.name: qsTr("Password")
                onAccepted: if (text.length >= 8) join.clicked()
            }
        }
        SetupButton {
            id: join
            visible: !page.pickEnterprise
            text: qsTr("Connect")
            active: pw.text.length >= 8
            onClicked: { Network.connectTo(page.pick, pw.text); pw.text = ""; page.sheet = "" }
        }
        SetupButton { text: page.pickEnterprise ? qsTr("OK") : qsTr("Cancel"); primary: false; onClicked: { pw.text = ""; page.sheet = "" } }
    }
    SetupSheet {
        title: qsTr("Set up without a connection?")
        body: qsTr("You can connect later from Settings. Until then you can't:")
        open: page.sheet === "off"
        onDismissed: page.sheet = ""
        Group {
            Repeater {
                model: [["update", qsTr("Check for and install updates")], ["clock", qsTr("Set the date and time automatically")],
                        ["store", qsTr("Install apps from the Store")]]
                SetupRow {
                    required property var modelData
                    required property int index
                    first: index === 0
                    last: index === 2
                    minHeight: 54
                    titleSize: 16
                    tappable: false
                    iconPaths: page.icons[modelData[0]]
                    title: modelData[1]
                }
            }
        }
        SetupButton { text: qsTr("Set up offline"); onClicked: { page.offline = true; page.sheet = ""; page.go("update") } }
        SetupButton { text: qsTr("Back to Wi-Fi"); primary: false; onClicked: page.sheet = "" }
    }
}

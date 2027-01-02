pragma Singleton
import QtQuick
import QtCore
import Wild.Ui
import WildSettings.Backend
import "settings-tree.js" as Tree

// Where every row of the Settings tree (settings-tree.js, from the "Settings:
// every menu" board) gets its value. A key the system has is bound to it:
// reading shows the live state and changing it changes the phone. A key
// with nothing behind it yet keeps the person's choice here, so a page
// never shows a value that is not true and nothing claims to act when it
// does not.
QtObject {
    id: store

    // The board's pages that have their own screen, or a live list in place
    // of the board's sample rows (TreePage and Settings home open these).
    readonly property var screens: ({
        "Wifi.dc.html": "WifiPage.qml",
        "Style.dc.html": "StylePage.qml",
        "StyleLock.dc.html": "StyleLockPage.qml",
        "Settings.dc.html": "UpdatesPage.qml",
        "FingerprintSettings.dc.html": "FingerprintPage.qml",
        saved: "WifiPage.qml",
        allapps: "AppsPage.qml",
        bt: "DevicesPage.qml",
        devices: "DevicesPage.qml",
        storage: "StoragePage.qml",
        battusage: "BatteryPage.qml",
        medical: "MedicalPage.qml",
        about: "AboutPage.qml",
        updates: "UpdatesPage.qml",
        backup: "BackupPage.qml",
        passwords: "PasswordsPage.qml",
        changepin: "ChangePinPage.qml",
        language: "LanguagePage.qml",
        datetime: "DateTimePage.qml",
        reset: "ResetPage.qml",
        nhist: "NotificationHistoryPage.qml",
        // The paired Wild OS PC (wildos-link); the board's Wild OS PC page
        // under Connection preferences opens it too.
        computer: "ComputerPage.qml",
        pclink: "ComputerPage.qml",
        // Live lists in place of the board's sample apps.
        appnotif: "NotificationAppsPage.qml",
        lang: "LanguagePage.qml",
        bedtime: "ModesPage.qml",
        defaults: "DefaultAppsPage.qml",
        // Do not disturb with its schedules, bedtime and exceptions.
        dnd: "ModesPage.qml",
        modes: "ModesPage.qml",
        // Hand-built pages wired better than the board's rows for the same
        // things: a real NetworkManager hotspot, the modem and SIM, the
        // contacts the emergency dialer reads, per-app CPU use and the
        // permission store's answers.
        hotspotwifi: "HotspotPage.qml",
        econtacts: "SafetyPage.qml",
        appbattery: "BatteryPage.qml",
        convos: "ConversationsPage.qml",
        perm_cam: ["PermissionPage.qml", { resource: "camera" }],
        perm_mic: ["PermissionPage.qml", { resource: "microphone" }],
        perm_loc: ["PermissionPage.qml", { resource: "location" }]
    })
    // Opens the screen a key has, if it has one; a screen is a file or a
    // file with the properties it opens with.
    function openScreen(stack, key) {
        const s = screens[key]
        if (s === undefined) return false
        if (Array.isArray(s)) stack.push(Qt.resolvedUrl(s[0]), s[1])
        else stack.push(Qt.resolvedUrl(s), {})
        return true
    }

    // What a button does: a screen to open, or an action. A button with
    // neither is left off its page rather than shown doing nothing.
    readonly property var buttons: ({
        "Add network": "WifiPage.qml",
        "Pair new device": "BluetoothPairPage.qml",
        "Change PIN": "ChangePinPage.qml",
        "Back up now": "BackupPage.qml",
        "Free up space": "StoragePage.qml",
        "Erase all data": "ResetPage.qml",
        "Open-source licences": "LegalPage.qml",
        "Wild OS licence": "LegalPage.qml",
        "Check for updates": () => Updates.check(),
        "Clear learnt words": () => store.clearLearnedWords(),
        "Change SIM PIN": () => store.pageRequested("sim-change"),
        "Unlock SIM": () => store.pageRequested("sim-unlock"),
        "Choose distracting apps": "tree:focusapps",
        // VPNs come from VPN apps (wild-apps' VPN service); this opens the
        // Store's VPN app, or the Store when there is none.
        "Add VPN": () => Apps.exists("org.wildos.Vpn") ? Apps.open("org.wildos.Vpn") : Apps.open("org.wildos.Store")
    })
    // Why a button cannot be pressed now, where it can be greyed.
    readonly property var buttonWhy: ({
        "Change SIM PIN": () => Mobile.why("sim") !== "" ? Mobile.why("sim")
                               : Mobile.simLocked ? "" : qsTr("Turn on Lock SIM first"),
        "Unlock SIM": () => Mobile.why("inserted")
    })

    // Rows that open a field to type a value in (TreePage), by the target
    // their nav row names: the field's title, text, hints and note, what
    // the row shows, why it is greyed, and what saving does.
    readonly property var entries: ({
        "entry:apn": {
            title: qsTr("Access point name"), placeholder: qsTr("For example, internet"),
            note: qsTr("The APN your carrier gives you for mobile data. Leave it empty to use the one Wild OS knows for your SIM's carrier."),
            hints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText,
            text: () => Mobile.apnAuto ? "" : Mobile.apn,
            summary: () => Mobile.apnAuto ? qsTr("From your carrier") : Mobile.apn,
            why: () => Mobile.why("inserted"),
            save: v => Mobile.setApn(v)
        },
        "entry:warnamt": {
            title: qsTr("Data warning"), placeholder: "8", note: qsTr("In GB. A notification says when this month's mobile data use passes it."),
            hints: Qt.ImhFormattedNumbersOnly,
            text: () => String(store.num("mobileConf", "data/warnGb", 8)),
            summary: () => store.num("mobileConf", "data/warnGb", 8) + " GB",
            why: () => store.whyNow("warn") !== "" ? store.whyNow("warn")
                       : store.switchOn("warn", true) ? "" : qsTr("Turn on Set data warning first"),
            save: v => store.saveGb("data/warnGb", v)
        },
        "entry:limitamt": {
            title: qsTr("Data limit"), placeholder: "10", note: qsTr("In GB. Mobile data turns off when this month's use reaches it. You can turn it back on."),
            hints: Qt.ImhFormattedNumbersOnly,
            text: () => String(store.num("mobileConf", "data/limitGb", 10)),
            summary: () => store.num("mobileConf", "data/limitGb", 10) + " GB",
            why: () => store.whyNow("limit") !== "" ? store.whyNow("limit")
                       : store.switchOn("limit", false) ? "" : qsTr("Turn on Set data limit first"),
            save: v => store.saveGb("data/limitGb", v)
        }
    })
    function saveGb(key, text) {
        const n = parseFloat(String(text).replace(",", "."))
        if (n > 0) mobileConf.setValue(key, Math.round(n * 100) / 100)
    }
    // This month's mobile data use as wild-mobile counts it.
    function usedThisMonth() {
        mobileData.revision
        const now = new Date()
        const month = now.getFullYear() + "-" + String(now.getMonth() + 1).padStart(2, "0")
        if (String(mobileData.value("data/month", "")) !== month) return "0 MB"
        const b = Number(mobileData.value("data/bytes", 0)) || 0
        return b >= 1e9 ? (b / 1e9).toFixed(2).replace(/\.00$/, "") + " GB" : Math.round(b / 1e6) + " MB"
    }

    // Pages of settings the hand-built pages had and the board left out.
    readonly property var keyboardLayouts: ({ "": qsTr("Follow the phone's language"), en: "English (QWERTY)", de: "Deutsch (QWERTZ)",
                                              fr: "Français (AZERTY)", es: "Español", it: "Italiano", pt: "Português" })
    readonly property var lockAfterLabels: ({ "0": qsTr("Immediately"), "5": qsTr("After 5 seconds"), "30": qsTr("After 30 seconds"),
                                              "60": qsTr("After 1 minute"), "300": qsTr("After 5 minutes") })
    readonly property var ownPages: ({
        kblayout: { title: qsTr("Layout"), rows: ["", "en", "de", "fr", "es", "it", "pt"].map(
            k => ["rad", "kblayout", keyboardLayouts[k], k === ""]) },
        lockafter: { title: qsTr("Lock after the screen turns off"), rows: ["0", "5", "30", "60", "300"].map(
            k => ["rad", "lockafter", lockAfterLabels[k], k === "5"]) },
        // In place of the board's: one mobile data connection has one APN,
        // the carrier's from the SIM or one typed in; the board's MMS entry,
        // Add and Reset have nothing behind them (no MMS app yet).
        apn: { title: qsTr("Access point names"), rows: [
            ["rad", "apnmode", "Automatic", true],
            ["rad", "apnmode", "Set by hand", false],
            ["nav", "Access point name", "", "entry:apn"]
        ] },
        // The board's, with the month's use and the amounts to set.
        datalimit: { title: qsTr("Data warning and limit"), rows: [
            ["val", "Used this month", ""],
            ["val", "Usage cycle reset", "1st of the month"],
            ["tog", "Set data warning", "warn", true],
            ["nav", "Data warning", "", "entry:warnamt"],
            ["tog", "Set data limit", "limit", false],
            ["nav", "Data limit", "", "entry:limitamt"]
        ] },
        // Its own screen; the rows are here so search finds them.
        computer: { title: qsTr("Computer"), rows: [
            qsTr("Pair with a computer"), qsTr("Lock computer"), qsTr("Send files"), qsTr("Notifications"),
            qsTr("Calls and texts"), qsTr("Clipboard"), qsTr("Photos and files"), qsTr("Instant hotspot"),
            qsTr("Camera"), qsTr("Approve requests"), qsTr("Lock it when I leave"), qsTr("Linked duress PIN"),
            qsTr("Continue on computer"), qsTr("Open my apps there"), qsTr("Live activities")
        ].map(label => ["nav", label, "", "computer"]) }
    })
    function keyFor(map, label) {
        for (const k in map) if (map[k] === label) return k
        return undefined
    }

    readonly property var pages: Object.assign({}, Tree.pages, ownPages)
    readonly property var roots: Tree.roots
    // Bumped when a value kept here changes, so bindings that read them
    // re-evaluate.
    property int revision: 0
    // A choice that needs more than a tap (a host name to type) asks the
    // page on screen to open what it needs.
    signal pageRequested(string what)

    property Settings kept: Settings { category: "tree" }
    // The files the older pages wrote, which the shell and keyboard read;
    // the tree's rows for the same things read and write them too.
    property IniFile shellConf: IniFile { name: "shell" }
    property IniFile styleConf: IniFile { name: "style" }
    property IniFile keyboardConf: IniFile { name: "keyboard" }
    // Per app network choices, read by wild-apps' sandbox at each start.
    property IniFile appNetConf: IniFile { name: "app-network" }
    // Always-on VPN and its lockdown (wild-apps' VPN service writes it too;
    // wildos-vpn-lockdown applies it as root).
    property IniFile vpnConf: IniFile { name: "vpn" }
    // This month's Wi-Fi use, counted by wild-mobile.
    property IniFile wifiDataConf: IniFile { name: "wifi-data" }
    // The VPN connections apps made: [{ uuid, name, app, state }].
    function vpnProfiles() {
        let owners = {}
        try { owners = JSON.parse(Sys.readFile(Sys.home() + "/.local/share/wildos/vpn/owners.json") || "{}") } catch (e) {}
        const byUuid = {}
        for (const app in owners) for (const u of owners[app]) byUuid[u] = app
        const out = []
        const all = Sys.run("nmcli", ["-t", "-f", "NAME,UUID,ACTIVE", "connection", "show"]).out || ""
        for (const line of all.split("\n")) {
            const f = line.split(":")
            if (f.length >= 3 && byUuid[f[1]] !== undefined)
                out.push({ uuid: f[1], name: f[0], app: byUuid[f[1]], active: f[2] === "yes" })
        }
        return out
    }
    function setAlwaysOnVpn(on, lockdown) {
        if (!on) {
            vpnConf.remove("always-on")
        } else {
            const p = vpnProfiles()
            const pick = p.find(v => v.active) || p[0]
            if (!pick) return
            vpnConf.setValue("always-on/uuid", pick.uuid)
            vpnConf.setValue("always-on/app", pick.app)
            vpnConf.setValue("always-on/lockdown", lockdown)
            Sys.start("nmcli", ["connection", "up", pick.uuid], () => {})
        }
        Sys.writeFile("/run/wildos-vpn/apply", Sys.run("id", ["-u"]).out)
        revision++
    }
    property IniFile cameraConf: IniFile { name: "camera" }
    property IniFile emergencyConf: IniFile { name: "emergency" }
    // Data warning, limit and emergency alert choices, which wild-mobile
    // acts on with Settings closed, and the month's use it counts.
    property IniFile mobileConf: IniFile { name: "mobile" }
    property IniFile mobileData: IniFile { name: "mobile-data" }
    readonly property bool mobileDaemon: Sys.exists("/usr/lib/systemd/user/wild-mobile.service")
    function iniSwitch(file, key, fallback) {
        return [() => store[file].revision >= 0 && store[file].boolValue(key, fallback), v => store[file].setValue(key, v)]
    }

    // Switches: key -> [read, write].
    readonly property var switches: ({
        wifi: [() => Network.wifiEnabled, v => Network.setWifiEnabled(v)],
        bton: [() => Bluetooth.powered, v => Bluetooth.setPowered(v)],
        nfc: [() => Device.nfcOn, v => Device.setNfcOn(v)],
        randmac: [() => Protection.privateWifiAddress, v => Protection.set("private-mac", v)],
        fwin: [() => Protection.firewall, v => Protection.set("firewall", v)],
        usbblock: [() => Protection.usbLock, v => Protection.set("usb-lock", v)],
        saveron: [() => Device.powerSaver, v => Device.setPowerSaver(v)],
        // style.conf appearance, which Wild.Ui and the shell draw from. Under
        // Auto (chosen on Wallpaper and style) the switch shows what the
        // shell has the screen in now (appearanceNow); a tap fixes it.
        dark: [() => Style.appearance === "auto" ? store.str("styleConf", "appearanceNow", "dark") !== "light" : Style.appearance !== "light",
               v => Style.setAppearance(v ? "dark" : "light")],
        mdata: [() => Network.mobileData, v => Network.setMobileData(v)],
        // The modem and SIM (Mobile, through ModemManager and the mobile
        // data connection's NetworkManager settings).
        roam: [() => Mobile.roaming, v => Mobile.setRoaming(v)],
        allow2g: [() => Mobile.allow2g, v => Mobile.setAllow2g(v)],
        usesim: [() => Mobile.enabled, v => Mobile.setEnabled(v)],
        // Off means picking a network by hand, from a search.
        autonet: [() => Mobile.manualNetwork === "",
                  v => { if (v) Mobile.selectNetwork("", ""); else store.pageRequested("mobile-networks") }],
        // Either way the SIM's PIN is asked for first (TreePage).
        simlock: [() => Mobile.simLocked, v => store.pageRequested(v ? "sim-lock-on" : "sim-lock-off")],
        warn: iniSwitch("mobileConf", "data/warn", true),
        limit: iniSwitch("mobileConf", "data/limit", false),
        // The kinds of cell broadcast alert wild-mobile sets on the modem.
        alerton: iniSwitch("mobileConf", "alerts/on", true),
        al1: iniSwitch("mobileConf", "alerts/extreme", true),
        al2: iniSwitch("mobileConf", "alerts/severe", true),
        al3: iniSwitch("mobileConf", "alerts/amber", true),
        al4: iniSwitch("mobileConf", "alerts/test", false),
        // Read by the shell, which shows an alert that arrives.
        al5: iniSwitch("mobileConf", "alerts/vibrate", true),
        bttether: [() => tetherState.split(" ").indexOf("bt") >= 0, v => setTether("bt", v)],
        ethtether: [() => tetherState.split(" ").indexOf("eth") >= 0, v => setTether("eth", v)],
        usbtether: [() => Protection.usbMode === "tether", v => Protection.setUsbMode(v ? "tether" : "none")],
        ssh: [() => Protection.sshServer, v => Protection.set("ssh", v)],
        sudo: [() => Protection.adminAccess, v => Protection.setAdminAccess(v, "")],
        camacc: [() => Style.cameraAllowed, v => Style.setCameraAllowed(v)],
        micacc: [() => Style.microphoneAllowed, v => Style.setMicrophoneAllowed(v)],
        loc: [() => Style.locationAllowed, v => Style.setLocationAllowed(v)],
        upnight: [() => Updates.night, v => Updates.setNight(v)],
        upmobile: [() => Updates.mobile, v => Updates.setMobile(v)],
        storagemgr: iniSwitch("shellConf", "storage/manager", true),
        sensitive: iniSwitch("styleConf", "lock/sensitive", false),
        lockcontrols: iniSwitch("styleConf", "lock/controls", true),
        amenu: iniSwitch("styleConf", "a11y/menu", false),
        mag: iniSwitch("styleConf", "a11y/magnifier", false),
        sts: iniSwitch("styleConf", "a11y/selectToSpeak", false),
        // The shell floats conversation messages as bubbles.
        bubbles: iniSwitch("styleConf", "notifications/bubbles", false),
        // Video apps (Reel) show the video's own subtitles.
        capon: iniSwitch("styleConf", "a11y/captions", false),
        // Phone sends it with a call to an emergency number (aml.cpp).
        eloc: iniSwitch("shellConf", "safety/emergencyLocation", true),
        // The shell watches the accelerometer for these (Power).
        ltw: iniSwitch("shellConf", "gestures/liftToWake", false),
        // Keeps the phone awake with the panel at its dimmest: more battery.
        aod: iniSwitch("shellConf", "display/alwaysOn", false),
        lift: iniSwitch("shellConf", "gestures/liftToCheck", false),
        flip: iniSwitch("shellConf", "gestures/flipToSilence", false),
        clip: iniSwitch("shellConf", "privacy/clipboardNotice", true),
        magtype: iniSwitch("styleConf", "a11y/magnifierFollow", true),
        // Developer options' own switch, which the shell reads too.
        devon: iniSwitch("styleConf", "dev/on", false),
        // Drawn by the compositor; the shell passes them on.
        taps: iniSwitch("styleConf", "dev/showTaps", false),
        ptr: iniSwitch("styleConf", "dev/pointerLocation", false),
        fps: iniSwitch("styleConf", "dev/frameRate", false),
        // Drawn by Wild.Ui in every app (LayoutBounds.qml).
        bounds: iniSwitch("styleConf", "dev/layoutBounds", false),
        focuson: iniSwitch("shellConf", "focus/on", false),
        // Extreme saver: Battery Saver, and every app's background work
        // stopped now and refused from here on (wild-apps' sandbox).
        extreme: [() => shellConf.revision >= 0 && shellConf.boolValue("power/extremeSaver", false),
                  v => {
                      shellConf.setValue("power/extremeSaver", v)
                      if (v) {
                          if (Device.hasPowerSaver) Device.setPowerSaver(true)
                          Sys.start("systemctl", ["--user", "stop", "wild-bg-*.service"], () => {})
                      }
                  }],
        rotate: [() => shellConf.revision >= 0 && !shellConf.boolValue("rotationLocked", true), v => shellConf.setValue("rotationLocked", !v)],
        dtw: iniSwitch("shellConf", "power/doubleTapWake", true),
        pwrend: iniSwitch("shellConf", "power/endsCall", false),
        hmalloc: iniSwitch("shellConf", "security/hardenedMemory", true),
        showpw: iniSwitch("styleConf", "a11y/showPasswords", false),
        flash: iniSwitch("shellConf", "notifications/flash", false),
        touchsound: iniSwitch("styleConf", "sounds/touch", false),
        mresume: iniSwitch("shellConf", "media/resume", false),
        pauseunused: iniSwitch("shellConf", "apps/pauseUnused", true),
        datasaver: iniSwitch("shellConf", "network/dataSaver", false),
        aovpn: [() => vpnConf.revision >= 0 && vpnConf.value("always-on/uuid", "") !== "",
                v => setAlwaysOnVpn(v, v && vpnConf.boolValue("always-on/lockdown", false))],
        killswitch: [() => vpnConf.revision >= 0 && vpnConf.boolValue("always-on/lockdown", false),
                     v => setAlwaysOnVpn(true, v)],
        wifinotify: iniSwitch("shellConf", "wifi/notifyOpen", false),
        wifiauto: iniSwitch("shellConf", "wifi/autoOn", false),
        netloc: [() => Protection.networkLocation, v => Protection.set("netloc", v)],
        dtmf: iniSwitch("styleConf", "sounds/dialTones", true),
        soson: iniSwitch("shellConf", "sos/on", false),
        sosalarm: iniSwitch("shellConf", "sos/alarm", true),
        sosloc: iniSwitch("shellConf", "sos/location", true),
        ttw: iniSwitch("shellConf", "power/tapToWake", true),
        pocket: iniSwitch("shellConf", "power/pocket", true),
        adbright: iniSwitch("shellConf", "display/adaptiveBrightness", true),
        wfn: iniSwitch("shellConf", "power/wakeForNotifications", true),
        dndon: iniSwitch("shellConf", "doNotDisturb", false),
        bold: iniSwitch("styleConf", "a11y/boldText", false),
        hct: [() => Sys.gsetting("org.gnome.desktop.a11y.interface", "high-contrast") === "true",
              v => { Sys.setGsetting("org.gnome.desktop.a11y.interface", "high-contrast", v ? "true" : "false"); styleConf.setValue("a11y/highContrast", v) }],
        noanim: [() => Sys.gsetting("org.gnome.desktop.interface", "enable-animations") === "false", v => store.setReduceMotion(v)],
        reducemotion: [() => Sys.gsetting("org.gnome.desktop.interface", "enable-animations") === "false", v => store.setReduceMotion(v)],
        bigptr: [() => Number(Sys.gsetting("org.gnome.desktop.interface", "cursor-size")) >= 40,
                 v => Sys.setGsetting("org.gnome.desktop.interface", "cursor-size", v ? "48" : "24")],
        // Everything wireless off at once; Wi-Fi and Bluetooth come back by
        // hand, as on Android. Read from the rfkill plugin, so the switch
        // follows the pull-down tile too.
        airplane: [() => Network.airplaneMode,
                   v => {
                       Network.setAirplaneMode(v)
                       if (v) { Network.setWifiEnabled(false); Bluetooth.setPowered(false) }
                       else Network.setWifiEnabled(true)
                   }],
        reader: [() => store.revision >= 0 && Sys.gsetting("org.gnome.desktop.a11y.applications", "screen-reader-enabled") === "true",
                 v => store.setReader(v)],
        autocap: iniSwitch("keyboardConf", "autoCapitalise", true),
        dblspace: iniSwitch("keyboardConf", "doubleSpaceFullStop", true),
        powerlocks: iniSwitch("shellConf", "power/powerKeyLocks", true),
        pinoff: iniSwitch("shellConf", "power/pinToPowerOff", false),
        // Vibration and haptics: the master switch and strength are
        // feedbackd's ceiling; the rest are style.conf keys the shell turns
        // into its touch haptics and the user's feedbackd theme.
        hapon: [() => Number(Sys.gsetting("org.sigxcpu.feedbackd", "max-haptic-strength")) > 0,
                v => Sys.setGsetting("org.sigxcpu.feedbackd", "max-haptic-strength", String(v ? store.hapticStrength() : 0))],
        vring: iniSwitch("styleConf", "haptics/ring", true),
        vnotif: iniSwitch("styleConf", "haptics/notifications", true),
        valarm: iniSwitch("styleConf", "haptics/alarms", true),
        vtouch: iniSwitch("styleConf", "haptics/touch", true),
        vfeed: iniSwitch("styleConf", "haptics/touch", true),
        nighton: iniSwitch("styleConf", "display/nightLight", false),
        dim: iniSwitch("styleConf", "a11y/extraDim", false),
        ci: iniSwitch("styleConf", "a11y/invertColours", false),
        cc: iniSwitch("styleConf", "a11y/colourCorrection", false),
        fwlan: [() => Protection.localDiscovery, v => Protection.set("discovery", v)],
        // Read by wild-power-saver, which runs with Settings closed.
        saveroff: iniSwitch("shellConf", "power/saverOffWhenCharged", true),
        lockdown: iniSwitch("styleConf", "lock/lockdownInMenu", true),
        mpin: iniSwitch("styleConf", "media/pin", true),
        volcam: iniSwitch("cameraConf", "volumeKeyShutter", true),
        // Sounds (the shell plays them; style.conf sounds/*).
        chsound: iniSwitch("styleConf", "sounds/charging", true),
        locksound: iniSwitch("styleConf", "sounds/lock", false),
        cooldown: iniSwitch("styleConf", "sounds/cooldown", true),
        ksound: iniSwitch("keyboardConf", "keySound", false),
        mono: [() => store.revision >= 0 && Sound.mono(), v => Sound.setMono(v)],
        dots: iniSwitch("styleConf", "notifications/dots", true),
        snooze: iniSwitch("styleConf", "notifications/snooze", true),
        battpct: iniSwitch("styleConf", "status/batteryPercent", true),
        scramble: iniSwitch("styleConf", "lock/scramble", false),
        lockmedia: iniSwitch("styleConf", "lock/media", true),
        mlock: iniSwitch("styleConf", "lock/media", true),
        autoconf: iniSwitch("shellConf", "lock/autoConfirm", true),
        dblcam: iniSwitch("shellConf", "power/doublePressCamera", true),
        stayawake: [() => shellConf.revision >= 0 && !shellConf.boolValue("power/suspendOnCharger", false),
                    v => shellConf.setValue("power/suspendOnCharger", !v)],
        swipe: iniSwitch("keyboardConf", "swipeTyping", true),
        kpop: iniSwitch("keyboardConf", "keyPopup", true),
        vkey: iniSwitch("keyboardConf", "haptics", true),
        kvib: iniSwitch("keyboardConf", "haptics", true),
        autocorrect: iniSwitch("keyboardConf", "autocorrect", true),
        suggest: iniSwitch("keyboardConf", "predictions", true),
        learn: iniSwitch("keyboardConf", "learning", true)
    })

    // Choices: group -> [read the chosen label, choose by label].
    readonly property var choices: ({
        nettype: [() => Mobile.networkType, l => Mobile.setNetworkType(l)],
        // Set by hand opens the field; nothing changes until an APN is typed.
        apnmode: [() => Mobile.apnAuto ? "Automatic" : "Set by hand",
                  l => { if (l === "Automatic") Mobile.setApn(""); else store.pageRequested("entry:apn") }],
        // The shell's lock/notifications values (docs/settings-keys.md).
        // Hide details, from Customise lock screen, has no row here and is
        // named as it is.
        lockn: [() => ({ "show-all": "Show all", "hide-silent": "Hide silent", "count": "Count only", "none": "Don't show",
                         "hide-details": qsTr("Hide details") })[Style.lockNotifications] || "Count only",
                l => Style.setLockNotifications(({ "Show all": "show-all", "Hide silent": "hide-silent", "Count only": "count", "Don't show": "none" })[l])],
        kblayout: [() => store.keyboardLayouts[store.str("keyboardConf", "layout", "")] || store.keyboardLayouts[""],
                   l => {
                       const k = store.keyFor(store.keyboardLayouts, l)
                       if (k === "") keyboardConf.remove("layout")
                       else if (k !== undefined) keyboardConf.setValue("layout", k)
                   }],
        lockafter: [() => store.lockAfterLabels[String(store.num("shellConf", "power/lockAfter", 5))] || store.lockAfterLabels["5"],
                    l => {
                        const k = store.keyFor(store.lockAfterLabels, l)
                        if (k !== undefined) shellConf.setValue("power/lockAfter", Number(k))
                    }],
        timeout: [() => store.timeoutLabel(Device.screenOffSeconds),
                  l => Device.setScreenOffSeconds(({ "15 seconds": 15, "30 seconds": 30, "1 minute": 60, "2 minutes": 120, "5 minutes": 300, "10 minutes": 600 })[l])],
        autoreboot: [() => Protection.restartWhenLocked ? Protection.restartHours + " hours" : "Off",
                     l => {
                         if (l === "Off") Protection.set("restart-locked", false)
                         else Protection.setRestartHours(parseInt(l))
                     }],
        animscale: [() => ({ "0": "Off", "0.5": "0.5×", "1": "1×", "1.5": "1.5×", "2": "2×" })[String(store.num("styleConf", "motionScale", 1))] || "1×",
                    l => styleConf.setValue("motionScale", ({ "Off": 0, "0.5×": 0.5, "1×": 1, "1.5×": 1.5, "2×": 2 })[l])],
        // Display > Colours: how the shell maps colours onto this wide-gamut
        // panel (display/colours in style.conf), as a Pixel's colour modes.
        colours: [() => ({ natural: "Natural", boosted: "Boosted", adaptive: "Adaptive" })[store.str("styleConf", "display/colours", "adaptive")] || "Adaptive",
                  l => styleConf.setValue("display/colours", ({ "Natural": "natural", "Boosted": "boosted", "Adaptive": "adaptive" })[l])],
        nightsched: [() => ({ none: "None", sun: "Sunset to sunrise", custom: "Custom time" })[store.str("styleConf", "display/nightSchedule", "sun")] || "Sunset to sunrise",
                     l => styleConf.setValue("display/nightSchedule", ({ "None": "none", "Sunset to sunrise": "sun", "Custom time": "custom" })[l])],
        pdns: [() => ({ off: "Off", auto: "Automatic", cloudflare: "Cloudflare", quad9: "Quad9", host: "Custom hostname" })[Protection.privateDns] || "Automatic",
               l => {
                   if (l === "Custom hostname") store.pageRequested("privatedns-host")
                   else Protection.setPrivateDns(({ "Off": "off", "Automatic": "auto", "Cloudflare": "cloudflare", "Quad9": "quad9" })[l])
               }],
        saversched: [() => ({ "0": "No schedule", "10": "At 10%", "15": "At 15%", "20": "At 20%" })[String(store.num("shellConf", "power/saverAt", 15))] || "At 15%",
                     l => shellConf.setValue("power/saverAt", ({ "No schedule": 0, "At 10%": 10, "At 15%": 15, "At 20%": 20 })[l])],
        charging: [() => Protection.adaptiveCharging ? "Adaptive" : Protection.chargeLimit < 100 ? "Limit to 80%" : "Always charge to 100%",
                   l => Protection.setChargeLimit(l === "Adaptive" ? 0 : l === "Limit to 80%" ? 80 : 100)],
        holddelay: [() => ({ "0.38": "Short", "0.8": "Medium", "1.5": "Long" })[String(store.num("styleConf", "a11y/holdSeconds", 0.38))] || "Short",
                    l => styleConf.setValue("a11y/holdSeconds", ({ "Short": 0.38, "Medium": 0.8, "Long": 1.5 })[l])],
        actiontime: [() => ({ "5": "Default", "10": "10 seconds", "30": "30 seconds", "60": "1 minute", "120": "2 minutes" })[String(store.num("styleConf", "a11y/bannerSeconds", 5))] || "Default",
                     l => styleConf.setValue("a11y/bannerSeconds", ({ "Default": 5, "10 seconds": 10, "30 seconds": 30, "1 minute": 60, "2 minutes": 120 })[l])],
        // Regional formats for apps to read (clock, calendar, weather).
        temp: [() => store.str("styleConf", "region/temperature", "Celsius"), l => styleConf.setValue("region/temperature", l)],
        fdow: [() => store.str("styleConf", "region/firstDay", "Monday"), l => styleConf.setValue("region/firstDay", l)],
        numbers: [() => store.str("styleConf", "region/numbers", "1,234.5"), l => styleConf.setValue("region/numbers", l)],
        ringtone: store.soundChoice("ringtone", "Tide", "wildos-ring-"),
        nsound: store.soundChoice("notification", "Drop", "wildos-notify-"),
        asound: store.soundChoice("alarm", "Rise", "wildos-alarm-"),
        hapstr: [() => kept.value("r_hapstr") || "Medium",
                 l => {
                     kept.setValue("r_hapstr", l)
                     if (Number(Sys.gsetting("org.sigxcpu.feedbackd", "max-haptic-strength")) > 0)
                         Sys.setGsetting("org.sigxcpu.feedbackd", "max-haptic-strength", String(store.hapticStrength()))
                 }],
        // What the USB port offers a computer (wild-usb), as Android's USB
        // preferences; it goes back to none at every start.
        usb: [() => ({ none: "No data transfer", mtp: "File transfer", ptp: "Photos (PTP)", tether: "USB tethering", midi: "MIDI" })[Protection.usbMode] || "No data transfer",
              l => Protection.setUsbMode(({ "No data transfer": "none", "File transfer": "mtp", "Photos (PTP)": "ptp", "USB tethering": "tether", "MIDI": "midi" })[l])],
        usbctl: [() => Protection.usbRole === "host" ? "This phone" : "Connected device",
                 l => Protection.setUsbRole(l === "This phone" ? "host" : "device")],
        ccmode: [() => ({ deuteranomaly: qsTr("Red-green (deuteranomaly)"), protanomaly: qsTr("Red-green (protanomaly)"),
                          tritanomaly: qsTr("Blue-yellow (tritanomaly)"), greyscale: qsTr("Greyscale") })[store.str("styleConf", "a11y/colourCorrectionMode", "deuteranomaly")],
                 l => styleConf.setValue("a11y/colourCorrectionMode", ({ "Red-green (deuteranomaly)": "deuteranomaly", "Red-green (protanomaly)": "protanomaly",
                                                                         "Blue-yellow (tritanomaly)": "tritanomaly", "Greyscale": "greyscale" })[l])],
        focussched: [() => ({ none: qsTr("None"), weekdays: qsTr("Weekdays 9 to 5"), custom: qsTr("Custom") })[store.str("shellConf", "focus/schedule", "none")] || qsTr("None"),
                     l => shellConf.setValue("focus/schedule", ({ "None": "none", "Weekdays 9 to 5": "weekdays", "Custom": "custom" })[l])],
        // Choosing another type opens the change, which saves lock/type
        // once the new one is set (ChangePinPage).
        screenlock: [() => ({ pin: "PIN", password: "Password", pattern: "Pattern" })[store.str("shellConf", "lock/type", "pin")] || "PIN",
                     l => store.pageRequested("lock:" + ({ "PIN": "pin", "Password": "password", "Pattern": "pattern" })[l])],
        capsize: [() => ({ small: "Small", medium: "Medium", large: "Large" })[store.str("styleConf", "a11y/captionSize", "medium")] || "Medium",
                  l => styleConf.setValue("a11y/captionSize", l.toLowerCase())],
        navmode: [() => store.str("styleConf", "gestures/navigation", "gestures") === "buttons" ? "3-button" : "Gestures",
                  l => styleConf.setValue("gestures/navigation", l === "3-button" ? "buttons" : "gestures")],
        ringmode: [() => ({ full: "Ring and vibrate", quiet: "Vibrate only", silent: "Silent" })[Sound.ringMode] || "Ring and vibrate",
                   l => Sound.setRingMode(({ "Ring and vibrate": "full", "Vibrate only": "quiet", "Silent": "silent" })[l])]
    })

    // Sliders, 0 to 100: key -> [read, write].
    readonly property var sliders: ({
        vol_media: [() => Sound.volume, v => Sound.setVolume(v)],
        // Clock plays alarms at this volume on the alarm stream.
        // Phone sets it on the call's audio as a call connects.
        vol_call: [() => store.num("styleConf", "sounds/callVolume", 70), v => styleConf.setValue("sounds/callVolume", v)],
        vol_alarm: [() => store.num("styleConf", "sounds/alarmVolume", 80), v => styleConf.setValue("sounds/alarmVolume", v)],
        bright: [() => Device.brightness, v => Device.setBrightness(v)],
        font: [() => Math.round((Style.textScale - 1) / 0.3 * 100), v => Style.setTextScale(1 + 0.3 * v / 100)],
        // 0.9 to 1.15 times, the board's 40 being the phone's own size.
        dsize: [() => Math.round((store.num("styleConf", "displayScale", 1) - 0.9) / 0.25 * 100),
                v => styleConf.setValue("displayScale", Math.round((0.9 + 0.25 * v / 100) * 100) / 100)],
        nightint: [() => store.num("styleConf", "display/nightIntensity", 50), v => styleConf.setValue("display/nightIntensity", Math.round(v))],
        vol_ring: [() => store.num("styleConf", "sounds/volume", 55),
                   v => styleConf.setValue("sounds/volume", Math.round(v))],
        balance: [() => store.revision >= 0 && Sound.balance(), v => Sound.setBalance(Math.round(v))],
        backsens: [() => store.num("styleConf", "gestures/backSensitivity", 50), v => styleConf.setValue("gestures/backSensitivity", Math.round(v))]
    })

    function hapticStrength() {
        return ({ "Light": 0.45, "Medium": 0.75, "Strong": 1.0 })[kept.value("r_hapstr") || "Medium"]
    }
    function str(file, key, fallback) {
        store[file].revision
        const v = store[file].value(key, fallback)
        return v === undefined || v === null || v === "" ? fallback : String(v)
    }
    // A sound choice: the label shown, stored lower case; picking one plays
    // it, as on Android. "None" and "Silent" play nothing.
    function soundChoice(key, fallback, prefix) {
        return [() => {
                    const v = store.str("styleConf", "sounds/" + key, fallback.toLowerCase())
                    return v.charAt(0).toUpperCase() + v.slice(1)
                },
                l => {
                    styleConf.setValue("sounds/" + key, l.toLowerCase())
                    if (l !== "None" && l !== "Silent") store.preview(prefix + l.toLowerCase(), store.num("styleConf", "sounds/volume", 55))
                }]
    }
    property bool previewing: false
    function preview(name, level) {
        if (previewing) return
        previewing = true
        const v = Math.pow(Math.max(0, Math.min(100, level)) / 100, 2)
        Sys.start("pw-play", ["--media-role=Notification", "--volume=" + v.toFixed(3), "/usr/share/sounds/wildos/stereo/" + name + ".wav"],
                  () => { store.previewing = false })
    }
    // Pages whose rows are this phone's own apps instead of the board's
    // sample ones (Network access, Unrestricted data, All files access).
    // undefined for every other page.
    // Titles of live pages the board has no page for.
    readonly property var liveTitles: ({ focusapps: qsTr("Distracting apps") })
    function liveRows(page) {
        revision
        const toggles = (apps, prefix, on) => apps.map(a => ["tog", a.name, prefix + a.id, on])
        if (page === "netperm") {
            const apps = Apps.withPermission("network", false)
            return apps.length ? toggles(apps, "net:", true) : [["val", qsTr("No app uses the network"), ""]]
        }
        if (page === "unrestricted") {
            const apps = Apps.withPermission("network", false)
            return apps.length ? toggles(apps, "unr:", false) : [["val", qsTr("No app uses the network"), ""]]
        }
        if (page === "screentime") {
            const used = usageToday()
            const rows = [["val", qsTr("Today"), duration(used.reduce((t, a) => t + a.seconds, 0))]]
            if (used.length) rows.push(["hdr", qsTr("Most used")])
            for (const a of used.slice(0, 8)) rows.push(["val", Apps.name(a.id) || a.id, duration(a.seconds)])
            rows.push(["hdr", ""], ["nav", qsTr("Focus mode"), "", "focus"])
            return rows
        }
        if (page === "unused") {
            const rows = [["tog", qsTr("Pause activity if unused"), "pauseunused", true]]
            const unused = unusedApps()
            if (!unused.length) rows.push(["val", qsTr("No unused apps"), ""])
            else {
                rows.push(["hdr", qsTr("Not opened for 3 months")])
                for (const id of unused) rows.push(["val", Apps.name(id) || id, ""])
            }
            return rows
        }
        if (page === "focusapps") {
            const apps = Apps.all().filter(a => ["org.wildos.Settings", "org.wildos.Phone"].indexOf(a.id) < 0)
            return apps.map(a => ["tog", a.name, "focus:" + a.id, false])
        }
        if (page === "vpn") {
            const rows = [["btn", "Add VPN", false]]
            const p = vpnProfiles()
            if (p.length) {
                rows.push(["hdr", qsTr("Saved")])
                for (const v of p) rows.push(["val", v.name, v.active ? qsTr("Connected") : qsTr("Not connected")])
            }
            rows.push(["hdr", qsTr("Options")],
                      ["tog", qsTr("Always-on VPN"), "aovpn", false],
                      ["tog", qsTr("Block connections without VPN"), "killswitch", false])
            return rows
        }
        // Data use: the phone's whole count for the month. Apps share one
        // network, so it is not split by app.
        if (page === "wifiusage") {
            const d = new Date()
            const month = d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0")
            const bytes = wifiDataConf.revision >= 0 && wifiDataConf.value("wifi/month", "") === month
                ? Number(wifiDataConf.value("wifi/bytes", 0)) : 0
            return [["val", qsTr("This month"), Sys.size(bytes)],
                    ["val", qsTr("Apps and system together"), ""]]
        }
        if (page === "appdata")
            return [["val", qsTr("This cycle"), Mobile.present ? usedThisMonth() : Sys.size(0)],
                    ["val", qsTr("Apps and system together"), ""]]
        // Permissions Wild OS apps cannot be given at all (platform level 1
        // has no contacts, nearby device or sensor access): said plainly.
        if (page === "perm_con") return [["val", qsTr("No app can read your contacts"), ""]]
        if (page === "perm_near") return [["val", qsTr("No app can find or connect to nearby devices"), ""]]
        if (page === "perm_sens") return [["val", qsTr("No app can read the phone's sensors"), ""]]
        if (page === "perm_files") {
            const folders = { "files:documents": qsTr("Documents"), "files:downloads": qsTr("Downloads"), "files:music": qsTr("Music"),
                              "files:pictures": qsTr("Pictures"), "files:videos": qsTr("Videos") }
            const rows = []
            for (const a of Apps.withPermission("files:", true)) {
                const which = Object.keys(folders).filter(f => Apps.withPermission(f, false).some(x => x.id === a.id)).map(f => folders[f])
                rows.push(["val", a.name, which.join(", ")])
            }
            return rows.length ? rows : [["val", qsTr("No app reads your files"), ""]]
        }
        if (page === "sp1") {
            const apps = Apps.withPermission("files:", true)
            return apps.length ? apps.map(a => ["val", a.name, qsTr("Chosen folders")])
                               : [["val", qsTr("No app reads your files"), ""]]
        }
        return undefined
    }

    // Screen time, from the shell's usage log (~/.local/state/wildos/usage).
    readonly property string usageDir: Sys.home() + "/.local/state/wildos/usage"
    function readUsage(file) {
        const out = {}
        let inApps = false
        for (const line of Sys.readFile(usageDir + "/" + file).split("\n")) {
            const t = line.trim()
            if (t.startsWith("[")) { inApps = t === "[apps]"; continue }
            const eq = t.indexOf("=")
            if (inApps && eq > 0) out[t.slice(0, eq)] = t.slice(eq + 1)
        }
        return out
    }
    function usageToday() {
        const d = new Date()
        const name = d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-" + String(d.getDate()).padStart(2, "0") + ".ini"
        const m = readUsage(name)
        return Object.keys(m).map(id => ({ id: id, seconds: Number(m[id]) || 0 }))
                     .filter(a => a.seconds >= 60).sort((a, b) => b.seconds - a.seconds)
    }
    function duration(seconds) {
        const m = Math.floor(seconds / 60)
        if (m < 60) return qsTr("%n min", "", m)
        return qsTr("%1 h %2 min").arg(Math.floor(m / 60)).arg(m % 60)
    }
    // Store apps not opened for 90 days; one never opened counts from
    // when it was installed (its folder's age).
    function unusedApps() {
        const last = readUsage("last-used.ini")
        const cutoff = Date.now() - 90 * 24 * 3600 * 1000
        return Apps.withPermission("", true).map(a => a.id).filter(id => {
            const t = last[id] ? Date.parse(last[id]) : Sys.fileTime(Sys.home() + "/.local/share/wildos/apps/" + id)
            return t > 0 && t < cutoff
        })
    }

    // Rows a page gains from what is chosen on it: Night Light's own hours
    // once Custom time is picked.
    // Keyboard and Lock screen also gain what the older Keyboard and
    // Privacy pages had and the board does not.
    function extraRows(page) {
        revision
        if (page === "nightsched" && choice("nightsched") === "Custom time")
            return [["hdr", qsTr("Custom time")],
                    ["nav", qsTr("Starts"), "", "time:display/nightFrom:22.00"],
                    ["nav", qsTr("Ends"), "", "time:display/nightTo:07.00"]]
        if (page === "keyboard")
            return [["hdr", ""],
                    ["nav", qsTr("Layout"), "", "kblayout"],
                    ["tog", qsTr("Capital letters"), "autocap", true],
                    ["tog", qsTr("Double space for full stop"), "dblspace", true]]
        // A SIM asking for its PIN (or PUK) at start: nothing else asks for
        // it yet, so it is unlocked from here.
        if ((page === "sim" || page === "simpin" || page === "sims") && (Mobile.lock === "pin" || Mobile.lock === "puk"))
            return [["hdr", ""], ["btn", "Unlock SIM", false]]
        if (page === "focussched" && choice("focussched") === qsTr("Custom"))
            return [["hdr", qsTr("Custom time")],
                    ["nav", qsTr("Starts"), "", "time:focus/from:09.00"],
                    ["nav", qsTr("Ends"), "", "time:focus/to:17.00"]]
        if (page === "colourmotion" && switchOn("cc", false))
            return [["hdr", qsTr("Correction mode")],
                    ["rad", "ccmode", qsTr("Red-green (deuteranomaly)"), true],
                    ["rad", "ccmode", qsTr("Red-green (protanomaly)"), false],
                    ["rad", "ccmode", qsTr("Blue-yellow (tritanomaly)"), false],
                    ["rad", "ccmode", qsTr("Greyscale"), false]]
        if (page === "lockscreen")
            return [["hdr", ""],
                    ["nav", qsTr("Lock after the screen turns off"), "", "lockafter"],
                    ["tog", qsTr("Power button locks instantly"), "powerlocks", true],
                    ["tog", qsTr("Require PIN to power off"), "pinoff", false]]
        return []
    }
    // "time:KEY:HH.MM" (a dot, as the target is split on colons).
    function timeValue(target) {
        const parts = target.split(":")
        return str("styleConf", parts[1], parts[2].replace(".", ":"))
    }
    function timeTitle(key) { return key === "display/nightFrom" || key === "focus/from" ? qsTr("Starts") : qsTr("Ends") }
    function setTime(key, value) {
        styleConf.setValue(key, value)
        revision++
    }
    function num(file, key, fallback) {
        store[file].revision
        const v = Number(store[file].value(key, fallback))
        return isNaN(v) ? fallback : v
    }
    // The shell follows the GNOME key; apps read style.conf at start.
    function setReduceMotion(on) {
        Sys.setGsetting("org.gnome.desktop.interface", "enable-animations", on ? "false" : "true")
        styleConf.setValue("a11y/reduceMotion", on)
    }
    // As Accessibility had it: GNOME's key for the next session, and Orca
    // now. Orca 48 asks xkbcomp about DISPLAY at start and stops without one.
    function setReader(on) {
        Sys.setGsetting("org.gnome.desktop.a11y.applications", "screen-reader-enabled", on ? "true" : "false")
        if (on) Sys.start("sh", ["-c", "DISPLAY=${DISPLAY:-:0} setsid orca --replace >/dev/null 2>&1 < /dev/null &"], () => {})
        else Sys.start("pkill", ["-x", "orca"], () => {})
    }
    // Buttons that act in place (buttons).
    function clearLearnedWords() {
        Sys.run("busctl", ["--user", "call", "org.wildos.Keyboard", "/org/wildos/Keyboard", "org.wildos.Keyboard", "ClearLearned"])
    }

    function timeoutLabel(s) {
        if (s <= 15) return "15 seconds"
        if (s <= 30) return "30 seconds"
        if (s <= 60) return "1 minute"
        if (s <= 120) return "2 minutes"
        if (s <= 300) return "5 minutes"
        return "10 minutes"
    }

    // Rows this phone cannot act on yet, by key or radio group, shown
    // greyed with why rather than as a switch that does nothing.
    readonly property string notYet: qsTr("Not available on this phone yet")
    readonly property string noDesktop: qsTr("Desktop mode is not built yet")
    readonly property string noIms: qsTr("Needs IMS, which ModemManager does not do")
    readonly property var unavailable: ({
        volte: noIms, wificall: qsTr("Needs IMS over Wi-Fi, which ModemManager does not do"),

hac: qsTr("This phone's audio driver has no hearing aid mode"),
protector: qsTr("The touch driver has no screen protector mode"),
        spat: qsTr("Wild OS has no spatial audio yet"), head: qsTr("Wild OS has no spatial audio yet"),
        fpswipe: qsTr("The fingerprint sensor does not report swipes"),
        multiuser: qsTr("Wild OS has one user for now"), lockusers: qsTr("Wild OS has one user for now"),
        dexauto: noDesktop, dextouch: noDesktop, dexscreen: noDesktop, dexres: noDesktop,
        adb: qsTr("There is no adb on Wild OS: use the SSH server"),
        autosync: qsTr("Wild OS has no accounts to sync yet"),
        // Kept for an alarm app; nothing raises an alarm yet.

        exploit: qsTr("Not something Wild OS can switch yet"),

    })
    // What this phone does not have at all is left off rather than greyed,
    // as Android leaves off what a phone lacks: a greyed row promises it.
    // No telecoil, no screen protector mode in the touch driver, no swipes
    // from an in-display fingerprint sensor, one user by design (D-model),
    // no adb (the SSH server), no Instant apps, no accounts to sync.
    readonly property var absentKeys: ["hac", "protector", "fpswipe", "multiuser", "lockusers", "adb",
                                       "exploit", "instant", "autosync", "spat", "head",
                                       // The Wi-Fi and Bluetooth chips cannot scan while switched off.
                                       "wscan", "bscan", "wifiscan",
                                       // No app can reach the sensors to be kept from them.
                                       "sensacc"]
    // Pages for hardware the phone lacks: desktop mode needs video out on
    // the USB port (DisplayPort), spatial audio head-tracking earbuds.
    readonly property bool hasVideoOut: Sys.listDir("/sys/class/drm", "*-DP-*").length > 0
    function pageAbsent(key) {
        if (key === "desktop" || key === "dexres") return !hasVideoOut
        // Special app access Wild OS has no counterpart for: apps cannot
        // draw over others, see notifications or usage, set exact alarms,
        // change system settings or float in picture-in-picture, and only
        // the Store installs apps.
        if (["sp2", "sp3", "sp4", "sp5", "sp6", "sp7", "sp8", "sp9"].indexOf(key) >= 0) return true
        // Passkeys need a platform authenticator the browser can call,
        // which QtWebEngine on Linux does not have.
        return key === "spatial" || key === "passkeys"
    }
    function rowAbsent(row) {
        if (row[0] === "nav") return pageAbsent(row[3])
        const k = row[0] === "rad" ? row[1] : (row[0] === "tog" || row[0] === "sld") ? row[2] : ""
        if (k === "usbctl") return Protection.usbRole === ""
        // No lock at all: the lock's secret is what encrypts the phone's
        // storage and saved passwords, so there is always one.
        if (k === "screenlock" && row[2] === "None") return true
        return k !== "" && absentKeys.indexOf(k) >= 0
    }
    // Bluetooth and Ethernet tethering (wild-tether, NetworkManager), read
    // when Settings starts and after every change.
    property string tetherState: ""
    function refreshTether() {
        Sys.start("/usr/libexec/wild-settings/wild-tether", ["status"], r => { tetherState = r.out.trim(); revision++ })
    }
    function setTether(what, on) {
        Sys.start("/usr/libexec/wild-settings/wild-tether", [what, on ? "on" : "off"], r => {
            if (r.code !== 0) tetherError = r.err.trim()
            refreshTether()
        })
    }
    property string tetherError: ""
    Component.onCompleted: refreshTether()

    // The battery saver's schedule and charger rule are carried out by
    // wild-power-saver with Settings closed; without it they would be saved
    // and never acted on.
    readonly property bool saverDaemon: Sys.exists("/usr/lib/systemd/user/wild-power-saver.service")
                                        || Sys.exists("/usr/lib/systemd/system/wild-power-saver.service")
    // Why a key is unavailable, with the rows whose support is found out
    // as Settings runs.
    function whyNow(key) {
        switch (key) {
        case "dtw": return Sys.shellCan("doubleTapWake") ? "" : qsTr("This phone's screen cannot wake to a touch yet")
        case "reader": return Sys.has("orca") ? "" : qsTr("The screen reader is not installed on this phone")
        // Wild.Ui's Theme gains boldText when apps can draw it.
        case "bold": return typeof Theme.boldText !== "undefined" ? "" : qsTr("Wild OS apps cannot draw bold text yet")
        case "hct": return typeof Theme.highContrast !== "undefined" ? "" : qsTr("Wild OS apps have no high contrast colours yet")
        case "saveron": return Device.hasPowerSaver ? "" : qsTr("Needs power-profiles-daemon, which is not on this phone")
        case "saveroff":
        case "saversched":
            if (!Device.hasPowerSaver) return qsTr("Needs power-profiles-daemon, which is not on this phone")
            return saverDaemon ? "" : qsTr("Needs wild-power-saver, which is not on this phone")
        case "mdata":
            if (Mobile.why("sim") !== "") return Mobile.why("sim")
            return Network.hasModem ? "" : qsTr("NetworkManager does not have the modem yet")
        case "roam":
        case "apnmode": return Mobile.why("inserted")
        case "usesim":
        case "simlock": return Mobile.why("sim")
        case "nettype":
            if (Mobile.why("sim") !== "") return Mobile.why("sim")
            return Mobile.networkTypes.length > 0 ? "" : qsTr("This modem does not say which networks it can use")
        case "allow2g":
            if (whyNow("nettype") !== "") return whyNow("nettype")
            return Mobile.networkTypes.indexOf("2G") >= 0 ? "" : qsTr("This modem has no 2G")
        case "autonet": return Mobile.why("on")
        case "warn":
        case "limit":
            if (Mobile.why("modem") !== "") return Mobile.why("modem")
            return mobileDaemon ? "" : qsTr("Needs wild-mobile, which is not on this phone")
        case "alerton":
            if (Mobile.why("sim") !== "") return Mobile.why("sim")
            if (!Mobile.cellBroadcast) return qsTr("This modem does not pass emergency alerts to Wild OS")
            return mobileDaemon ? "" : qsTr("Needs wild-mobile, which is not on this phone")
        case "al1":
        case "al2":
        case "al3":
        case "al4":
        case "al5":
            if (whyNow("alerton") !== "") return whyNow("alerton")
            return switchOn("alerton", true) ? "" : qsTr("Turn on Allow alerts first")
        case "bttether": return Bluetooth.available && Bluetooth.powered ? "" : qsTr("Turn on Bluetooth first")
        case "ethtether":
            return tetherState.split(" ").indexOf("eth-ready") >= 0 || tetherState.split(" ").indexOf("eth") >= 0
                ? "" : qsTr("Plug a USB Ethernet adapter into the phone")
        case "usb":
        case "usbtether": return Protection.usbAvailable ? "" : qsTr("This phone's USB port cannot act as a USB device")
        case "hmalloc": return Sys.exists("/usr/lib/hardened_malloc/libhardened_malloc-light.so") ? "" : qsTr("hardened_malloc is not installed")
        case "flash": return Sys.listDir("/sys/class/leds", "*torch*").length + Sys.listDir("/sys/class/leds", "*flash*").length > 0 ? "" : qsTr("This phone has no camera light")
        case "vol_alarm":
        case "valarm":
        case "asound": return Sys.exists("/usr/bin/wild-clock") ? "" : qsTr("Needs Clock, which is not on this phone")
        case "ltw":
        case "lift":
        case "flip": return Device.hasAccelerometer === false ? qsTr("This phone has no accelerometer") : ""
        case "wifiauto": return Network.hasModem ? "" : qsTr("Needs the mobile network, to know where the phone is")
        case "aovpn": return vpnProfiles().length ? "" : qsTr("Add a VPN first")
        case "killswitch": return switchOn("aovpn", false) ? "" : qsTr("Turn on Always-on VPN first")
        case "nfc": return Device.hasNfc ? "" : qsTr("This phone has no NFC")
        case "ssh": return Protection.sshAvailable ? "" : qsTr("The SSH server is not installed")
        case "sudo": return Protection.sudoAvailable ? "" : qsTr("sudo is not installed")
        case "charging": return Protection.chargeLimitAvailable ? "" : qsTr("This phone's charger driver has no charge limit")
        }
        return unavailable[key] !== undefined ? unavailable[key] : ""
    }
    // A greyed switch shows off, except where that would be untrue.
    readonly property var fixedOn: ({})
    // Pages of sample rows with nothing real behind them yet, greyed where
    // they are opened from.
    readonly property var unavailablePages: ({

    })
    // Developer options do nothing until the page's own switch is on.
    readonly property var devKeys: ["ssh", "sudo", "adb", "taps", "ptr", "bounds", "fps", "stayawake", "animscale"]
    function whyUnavailable(row, depth) {
        const k = row[0] === "rad" ? row[1] : row[2]
        // Adaptive charging holds at 80% until shortly before you get up,
        // which Clock's next alarm tells it.
        if (row[0] === "rad" && k === "charging" && row[2] === "Adaptive")
            return whyNow(k) !== "" ? whyNow(k) : Sys.exists("/usr/bin/wild-clock") ? "" : qsTr("Needs Clock, to know when you get up")
        // Each network type on its own: the modem's plugin may not offer it,
        // even on a phone that has it (5G on the Pixel 6), and 2G
        // only waits for Allow 2G, as on Android.
        if (row[0] === "rad" && k === "nettype") {
            if (whyNow(k) !== "") return whyNow(k)
            if (Mobile.networkTypes.indexOf(row[2]) < 0) return qsTr("Wild OS can't use %1 on this phone yet").arg(row[2])
            return row[2] === "2G" && !Mobile.allow2g ? qsTr("Turn on Allow 2G first") : ""
        }
        if (row[0] === "btn") return buttonWhy[row[1]] !== undefined ? buttonWhy[row[1]]() : ""
        if (devKeys.indexOf(k) >= 0 && !switchOn("devon", false) && whyNow(k) === "")
            return qsTr("Turn on Use developer options first")
        // A page with nothing on it this phone can use is greyed where it is
        // opened from too.
        if (row[0] === "nav") {
            const target = row[3]
            if (unavailablePages[target] !== undefined) return unavailablePages[target]
            if (screens[target] !== undefined) return ""
            if (entries[target] !== undefined) return entries[target].why()
            const p = pages[target]
            if (!p || (depth || 0) > 3) return ""
            let why = ""
            for (const r of p.rows.concat(extraRows(target))) {
                if (r[0] === "val" || r[0] === "meter") {
                    if (shownValue(target, r)) return ""
                    continue
                }
                if (r[0] === "link" || (r[0] === "btn" && buttons[r[1]] !== undefined && whyUnavailable(r) === "")) return ""
                if (r[0] !== "tog" && r[0] !== "rad" && r[0] !== "sld" && r[0] !== "nav") continue
                const w = whyUnavailable(r, (depth || 0) + 1)
                if (w === "") return ""
                why = w
            }
            return why !== "" ? why : notYet
        }
        const key = row[0] === "rad" ? row[1] : (row[0] === "tog" || row[0] === "sld") ? row[2] : ""
        return key !== "" ? whyNow(key) : ""
    }

    // A value row's text: live where the phone knows it, the board's where
    // it is true on every Wild OS phone, and undefined for the board's
    // sample figures, which are left off the page.
    function valueOf(page, row) {
        revision
        if (liveRows(page) !== undefined) return row[2]
        if (row[0] === "meter")
            return page === "battery" ? (Device.hasBattery ? Device.batteryUntil : qsTr("No battery")) : undefined
        switch (page + "/" + row[1]) {
        case "battery/Battery health": return Device.batteryHealth !== "" ? Device.batteryHealth : undefined
        case "security/Encryption": return Device.encrypted ? qsTr("Encrypted") : qsTr("Not encrypted")
        case "security/Security update": return Device.systemDate !== "" ? Device.systemDate : undefined
        case "pdns/Hostname": return Protection.privateDns === "host" ? Protection.privateDnsHost : undefined
        case "admins/No device admin apps": return ""
        // Every authority the phone trusts (ca-certificates) and the ones
        // added to it by hand (update-ca-certificates' local folder).
        case "trusted/System certificates": return String(Sys.listDir("/etc/ssl/certs", "*.pem").length)
        case "trusted/User certificates": return String(Sys.listDir("/usr/local/share/ca-certificates", "*.crt").length)
        case "users/You": return row[2]
        case "sim/Carrier": return Mobile.operatorName !== "" ? Mobile.operatorName : undefined
        case "sims/SIM 1": return Mobile.present ? Mobile.status : undefined
        case "appdata/This cycle":
        case "datalimit/Used this month": return Mobile.present ? usedThisMonth() : undefined
        case "datalimit/Usage cycle reset": return Mobile.present ? row[2] : undefined
        }
        return undefined
    }
    function meterPercent(page) { return page === "battery" ? Device.batteryPercent : 0 }
    function shownValue(page, row) { return valueOf(page, row) !== undefined }
    // A row's label, where the board's carries a sample figure.
    function labelOf(row) {
        if (row[0] === "nav" && row[3] === "allapps") return qsTr("See all %1 apps").arg(Apps.count)
        return row[0] === "rad" ? row[2] : (row[1] || "")
    }

    function bound(key) { return switches[key] !== undefined || sliders[key] !== undefined }

    function switchOn(key, fallback) {
        revision
        if (key.startsWith("net:")) return appNetConf.revision >= 0 && appNetConf.boolValue(key.slice(4) + "/allowed", true)
        if (key.startsWith("unr:")) return appNetConf.revision >= 0 && appNetConf.boolValue(key.slice(4) + "/unrestricted", false)
        if (key.startsWith("focus:")) return shellConf.revision >= 0 && shellConf.listValue("focus/apps").indexOf(key.slice(6)) >= 0
        if (switches[key]) return switches[key][0]()
        const v = kept.value("t_" + key)
        return v === undefined ? fallback : (v === true || v === "true")
    }
    function setSwitch(key, on) {
        // Administrator access is turned on only after a warning and the
        // PIN (TreePage); off takes effect at once.
        if (key === "sudo" && on) {
            pageRequested("admin-access")
            return
        }
        if (key.startsWith("focus:")) {
            const id = key.slice(6)
            const list = shellConf.listValue("focus/apps").filter(a => a !== id)
            if (on) list.push(id)
            shellConf.setValue("focus/apps", list)
            revision++
            return
        }
        if (key.startsWith("net:") || key.startsWith("unr:")) {
            // Taken at the app's next start: one that is running starts again.
            const id = key.slice(4)
            appNetConf.setValue(id + (key.startsWith("net:") ? "/allowed" : "/unrestricted"), on)
            if (key.startsWith("net:") && Apps.running(id)) Apps.stop(id)
            revision++
            return
        }
        if (switches[key]) switches[key][1](on)
        else kept.setValue("t_" + key, on)
        revision++
    }

    // The chosen label of a group; undefined when none was chosen and the
    // group is not bound, so the page falls back to the board's default.
    function choice(group) {
        revision
        if (choices[group]) return choices[group][0]()
        return kept.value("r_" + group)
    }
    function choose(group, label) {
        if (choices[group]) choices[group][1](label)
        else kept.setValue("r_" + group, label)
        revision++
    }

    function slider(key, fallback) {
        revision
        if (sliders[key]) return sliders[key][0]()
        const v = kept.value("s_" + key)
        return v === undefined ? fallback : Number(v)
    }
    function setSlider(key, value) {
        if (sliders[key]) sliders[key][1](value)
        else kept.setValue("s_" + key, value)
        revision++
    }

    // What a row that opens a page shows on its right: the live state where
    // the system has one, else the page's current choice or main switch.
    // Never the board's sample figures.
    function permissionSummary(resource, allowed) {
        if (!allowed) return qsTr("Off for all apps")
        const n = Protection.appPermissions(resource).filter(p => p.value === "allow").length
        return n === 0 ? qsTr("Apps ask first") : n === 1 ? qsTr("1 app allowed") : qsTr("%1 apps allowed").arg(n)
    }
    function summary(page) {
        revision
        if (page.startsWith("time:")) return timeValue(page)
        if (entries[page] !== undefined) return entries[page].why() === "" ? entries[page].summary() : ""
        switch (page) {
        case "sim": return Mobile.status
        case "sims": return !Mobile.present ? "" : Mobile.simPresent ? "1" : qsTr("None")
        case "apn": return whyNow("apnmode") !== "" ? "" : Mobile.apnAuto ? qsTr("From your carrier") : Mobile.apn
        case "datalimit": return Mobile.present ? qsTr("%1 used this month").arg(usedThisMonth()) : ""
        case "perm_cam": return Protection.permissionsRevision >= 0 ? permissionSummary("camera", Style.cameraAllowed) : ""
        case "perm_mic": return Protection.permissionsRevision >= 0 ? permissionSummary("microphone", Style.microphoneAllowed) : ""
        case "perm_loc": return Protection.permissionsRevision >= 0 ? permissionSummary("location", Style.locationAllowed) : ""
        case "econtacts": {
            const n = emergencyConf.revision >= 0 ? emergencyConf.listValue("contacts").length : 0
            return n === 0 ? qsTr("None") : String(n)
        }
        case "net":
        case "internet": return Network.connectedSsid !== "" ? Network.connectedSsid : (Network.wifiEnabled ? "" : qsTr("Off"))
        case "devices": return Bluetooth.powered ? "" : qsTr("Off")
        case "bt": return Bluetooth.powered ? qsTr("On") : qsTr("Off")
        case "screenlock": return choice("screenlock")
        case "battery": return Device.hasBattery ? Device.batteryPercent + "%" : ""
        case "location": return Style.locationAllowed ? qsTr("On") : qsTr("Off")
        case "saver": return Device.powerSaver ? qsTr("On") : qsTr("Off")
        case "dnd": return switchOn("dndon", false) ? qsTr("On") : qsTr("Off")
        case "updates": return Updates.summary
        case "lang":
        case "language": return Device.languageName
        case "charging": return Protection.chargeLimitAvailable ? choice("charging") : ""
        case "computer":
        case "pclink": return Link.summary
        case "datasaver": return switchOn("datasaver", false) ? qsTr("On") : qsTr("Off")
        case "unrestricted": {
            const n = appNetConf.revision >= 0 ? Apps.withPermission("network", false).filter(a => appNetConf.boolValue(a.id + "/unrestricted", false)).length : 0
            return qsTr("%n app(s)", "", n)
        }
        case "netperm": {
            const n = appNetConf.revision >= 0 ? Apps.withPermission("network", false).filter(a => !appNetConf.boolValue(a.id + "/allowed", true)).length : 0
            return n === 0 ? qsTr("All allowed") : qsTr("%n blocked", "", n)
        }
        case "sp1": return qsTr("%n app(s)", "", Apps.withPermission("files:", true).length)
        }
        // The page's choice or its first switch, never one this phone
        // cannot act on: a greyed Mobile data is not "On".
        const p = pages[page]
        if (!p) return ""
        let group = "", def = ""
        for (const row of p.rows) {
            if (row[0] === "rad" && whyNow(row[1]) === "") {
                if (group === "") group = row[1]
                if (group === row[1] && row[3]) def = row[2]
            }
        }
        if (group !== "") {
            const c = choice(group)
            return c !== undefined && c !== null && c !== "" ? c : def
        }
        const first = p.rows[0]
        if (first && first[0] === "tog" && whyUnavailable(first) === "") return switchOn(first[2], first[3]) ? qsTr("On") : qsTr("Off")
        return ""
    }

    // A link row's value: live where a screen has one (the Wi-Fi list shows
    // the joined network), the board's text otherwise.
    function linkValue(row) {
        revision
        if (row[3] === "Wifi.dc.html") return summary("internet")
        if (row[3] === "FingerprintSettings.dc.html") {
            const n = Fingerprint.fingers.length
            return n === 0 ? qsTr("Not set up") : String(n)
        }
        return row[2] || ""
    }

    // Every page and row by name, for search.
    function search(text) {
        const q = text.trim().toLowerCase()
        if (q.length < 2) return []
        const out = []
        for (const key in pages) {
            if (pageAbsent(key)) continue
            const p = pages[key]
            if (p.title.toLowerCase().indexOf(q) >= 0) out.push({ page: key, title: p.title, where: "" })
            for (const row of p.rows) {
                if (rowAbsent(row)) continue
                const label = labelOf(row)
                if ((row[0] === "val" || row[0] === "meter") && !shownValue(key, row)) continue
                if (typeof label === "string" && row[0] !== "hdr" && label.toLowerCase().indexOf(q) >= 0)
                    out.push({ page: key, title: label, where: p.title })
            }
            if (out.length > 40) break
        }
        return out
    }
}

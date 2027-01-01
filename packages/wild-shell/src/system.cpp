#include "system.h"

#include "dbusasync.h"
#include "gsetting.h"

#include <QDBusObjectPath>
#include <QDBusServiceWatcher>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QFutureWatcher>
#include <QRegularExpression>
#include <QSettings>
#include <QStandardPaths>
#include <QVariantAnimation>
#include <QtConcurrent/QtConcurrentRun>
#include <algorithm>
#include <memory>

using namespace DBusAsync;

static const char *UPOWER = "org.freedesktop.UPower";
static const char *UPOWER_DISPLAY = "/org/freedesktop/UPower/devices/DisplayDevice";
static const char *NM = "org.freedesktop.NetworkManager";
static const char *NM_PATH = "/org/freedesktop/NetworkManager";
static const char *NM_DEVICE = "org.freedesktop.NetworkManager.Device";
static const char *NM_ACTIVE = "org.freedesktop.NetworkManager.Connection.Active";
static const char *BLUEZ = "org.bluez";
static const char *LOGIN1 = "org.freedesktop.login1";
static const char *LOGIN1_SESSION = "/org/freedesktop/login1/session/auto";
static const char *RFKILL = "org.gnome.SettingsDaemon.Rfkill";

// NetworkManager's numbers for the few states the shell cares about.
enum { NmDeviceWifi = 2, NmDeviceActivated = 100, NmModeAp = 3 };

static QList<QDBusObjectPath> pathList(const QVariant &v)
{
    QList<QDBusObjectPath> out;
    if (v.canConvert<QDBusArgument>()) {
        v.value<QDBusArgument>() >> out;
    } else {
        out = v.value<QList<QDBusObjectPath>>();
    }
    return out;
}

static QString pathOf(const QVariant &v)
{
    const QString p = v.value<QDBusObjectPath>().path();
    return p == "/" ? QString() : p;
}

System::System(QObject *parent)
    : QObject(parent)
    , m_settings("wildos", "shell")
{
    // Only root can write in /run/wildos (wildos-pin-sync); a token anyone
    // else could have made is not one. The boot hand-over deletes it once the
    // first shell is on screen, which makes it once per start.
    const QFileInfo token(QStringLiteral("/run/wildos/start-unlocked"));
    const QFileInfo tokenDir(token.absolutePath());
    m_startUnlocked = token.exists() && token.ownerId() == 0 && tokenDir.ownerId() == 0
                      && !(token.permissions() & (QFile::WriteGroup | QFile::WriteOther))
                      && !(tokenDir.permissions() & (QFile::WriteGroup | QFile::WriteOther));
    auto sys = QDBusConnection::systemBus();

    sys.connect(UPOWER, UPOWER_DISPLAY, PROPS, "PropertiesChanged", this,
                SLOT(batteryPropertiesChanged(QString, QVariantMap, QStringList)));
    sys.connect(UPOWER, "/org/freedesktop/UPower", PROPS, "PropertiesChanged", this,
                SLOT(upowerPropertiesChanged(QString, QVariantMap, QStringList)));
    refreshBattery();

    // NetworkManager sends several changes a second while it connects or
    // scans; one read after they settle is enough.
    m_networkDebounce.setSingleShot(true);
    m_networkDebounce.setInterval(120);
    connect(&m_networkDebounce, &QTimer::timeout, this, &System::refreshNetwork);
    sys.connect(NM, NM_PATH, PROPS, "PropertiesChanged", this, SLOT(scheduleNetwork()));
    refreshNetwork();

    auto *btWatch = new QDBusServiceWatcher(BLUEZ, sys, QDBusServiceWatcher::WatchForOwnerChange, this);
    connect(btWatch, &QDBusServiceWatcher::serviceOwnerChanged, this, &System::refreshBluetooth);
    sys.connect(BLUEZ, "/", "org.freedesktop.DBus.ObjectManager", "InterfacesAdded",
                this, SLOT(bluezObjectsChanged()));
    sys.connect(BLUEZ, "/", "org.freedesktop.DBus.ObjectManager", "InterfacesRemoved",
                this, SLOT(bluezObjectsChanged()));
    QDBusConnection::sessionBus().connect(RFKILL, "/org/gnome/SettingsDaemon/Rfkill", PROPS,
                                          "PropertiesChanged", this, SLOT(bluezObjectsChanged()));
    // A device connecting or going changes its own object, not the adapter.
    sys.connect(BLUEZ, QString(), PROPS, "PropertiesChanged", this, SLOT(bluezObjectsChanged()));
    refreshBluetooth();

    // Location in use: GeoClue says whether any app holds a client.
    sys.connect("org.freedesktop.GeoClue2", "/org/freedesktop/GeoClue2/Manager", PROPS, "PropertiesChanged",
                this, SLOT(locationPropertiesChanged()));
    readLocationInUse();
    // Camera and microphone in use, and the Wi-Fi signal, which the access
    // point reports on its own object: looked at every 3 s (10 s under
    // Battery saver), only with the screen on. Each look walks every
    // process's open files, and nothing shows it with the screen off.
    connect(&m_statusPoll, &QTimer::timeout, this, [this] {
        scanDevicesInUse();
        if (m_wifiConnected && ++m_wifiPolls % 7 == 0) {
            scheduleNetwork();
        }
    });
    updateStatusPoll();

    findBacklight();
    // A new phone starts at whatever the bootloader left, about 6% on the
    // 6T. Until the light sensor or the person sets a level, it is 55%.
    if (!m_settings.contains("display/firstBrightness") && !m_backlight.isEmpty()) {
        m_settings.setValue("display/firstBrightness", true);
        if (m_brightness < 40) {
            applyBrightness(55);
        }
    }
    watchAudio();
    watchSettings();

    // feedbackd's profile is the ringer switch; the GNOME animation setting
    // is what accessibility settings change for reduced motion.
    m_ringerSetting = new GSetting("org.sigxcpu.feedbackd", "profile", this);
    connect(m_ringerSetting, &GSetting::changed, this, &System::refreshRinger);
    refreshRinger();
    m_motionSetting = new GSetting("org.gnome.desktop.interface", "enable-animations", this);
    connect(m_motionSetting, &GSetting::changed, this, &System::refreshMotion);
    refreshMotion();
}

void System::setScreenOn(bool on)
{
    if (on == m_screenOn) {
        return;
    }
    m_screenOn = on;
    if (on) {
        // What changed in the dark shows on the first frame back.
        scanDevicesInUse();
        scheduleNetwork();
    }
    updateStatusPoll();
}

void System::setSaver(bool on)
{
    if (on == m_saver) {
        return;
    }
    m_saver = on;
    updateStatusPoll();
}

void System::updateStatusPoll()
{
    m_statusPoll.setInterval(m_saver ? 10000 : 3000);
    if (m_screenOn) {
        m_statusPoll.start();
    } else {
        m_statusPoll.stop();
    }
}

void System::refreshBattery()
{
    auto sys = QDBusConnection::systemBus();
    getAll(sys, UPOWER, UPOWER_DISPLAY, "org.freedesktop.UPower.Device", this,
           [this](const QVariantMap &p) { applyBattery(p); });
    getAll(sys, UPOWER, "/org/freedesktop/UPower", UPOWER, this, [this](const QVariantMap &p) {
        upowerPropertiesChanged(UPOWER, p, {});
    });
}

void System::applyBattery(const QVariantMap &p)
{
    if (p.contains("IsPresent")) {
        m_hasBattery = p.value("IsPresent").toBool();
    }
    if (p.contains("Percentage")) {
        m_battery = qRound(p.value("Percentage").toDouble());
    }
    if (p.contains("State")) {
        const uint state = p.value("State").toUInt();
        m_charging = state == 1 || state == 4; // charging, fully charged
        m_batteryState = state;
    }
    emit batteryChanged();
}

void System::batteryPropertiesChanged(const QString &, const QVariantMap &changed, const QStringList &invalidated)
{
    if (!invalidated.isEmpty()) {
        refreshBattery();
        return;
    }
    applyBattery(changed);
}

void System::upowerPropertiesChanged(const QString &, const QVariantMap &changed, const QStringList &)
{
    if (changed.contains("OnBattery")) {
        const bool on = changed.value("OnBattery").toBool();
        if (on != m_onBattery) {
            m_onBattery = on;
            emit batteryChanged();
        }
    }
}

void System::scheduleNetwork()
{
    m_networkDebounce.start();
}

// One pass reads NetworkManager's state in a chain of asynchronous calls and
// shows the result once, at the end, so the status bar never shows half of
// an update. A newer pass makes an older one's replies count for nothing.
void System::refreshNetwork()
{
    const int generation = ++m_networkGeneration;
    auto sys = QDBusConnection::systemBus();
    getAll(sys, NM, NM_PATH, NM, this, [this, generation, sys](const QVariantMap &nm) {
        if (generation != m_networkGeneration || nm.isEmpty()) {
            return;
        }
        m_wifiEnabled = nm.value("WirelessEnabled").toBool();
        // NM_CONNECTIVITY_FULL; anything less on a connected network is the
        // status bar's "no internet" mark.
        m_online = nm.value("Connectivity").toUInt() == 4;
        readVpn(nm.value("ActiveConnections"));
        const QString primary = pathOf(nm.value("PrimaryConnection"));
        const auto devices = pathList(nm.value("Devices"));
        // A driver reload (the Pixel's Wi-Fi is unloaded around every sleep)
        // makes NetworkManager drop the device and add a new one under a new
        // path; the old path answers nothing, so look for the new one.
        if (!m_wifiDevice.isEmpty() &&
            std::none_of(devices.begin(), devices.end(),
                         [this](const QDBusObjectPath &d) { return d.path() == m_wifiDevice; })) {
            QDBusConnection::systemBus().disconnect(NM, m_wifiDevice, PROPS, "PropertiesChanged", this,
                                                    SLOT(scheduleNetwork()));
            m_wifiDevice.clear();
        }
        if (!m_wifiDevice.isEmpty()) {
            readWifiDevice(generation, primary);
            return;
        }
        auto pending = std::make_shared<int>(devices.size());
        if (devices.isEmpty()) {
            readWifiDevice(generation, primary);
        }
        for (const QDBusObjectPath &dev : devices) {
            const QString path = dev.path();
            get(sys, NM, path, NM_DEVICE, "DeviceType", this,
                [this, generation, path, primary, pending, sys](const QVariant &type) {
                    auto done = [this, generation, primary, pending]() {
                        if (--*pending == 0 && generation == m_networkGeneration) {
                            readWifiDevice(generation, primary);
                        }
                    };
                    if (type.toUInt() != NmDeviceWifi) {
                        done();
                        return;
                    }
                    // Broadcom's Wi-Fi Aware interface (aware_nmi0) is a Wi-Fi
                    // device too, listed before wlan0, but NetworkManager does
                    // not manage it: it never scans or connects.
                    get(sys, NM, path, NM_DEVICE, "Managed", this, [this, path, done](const QVariant &managed) {
                        if (managed.toBool() && m_wifiDevice.isEmpty()) {
                            m_wifiDevice = path;
                            QDBusConnection::systemBus().connect(NM, m_wifiDevice, PROPS, "PropertiesChanged", this,
                                                                 SLOT(scheduleNetwork()));
                        }
                        done();
                    });
                });
        }
    });
}

void System::readWifiDevice(int generation, const QString &primary)
{
    struct Net {
        QString networkName, wifiName, hotspotConnection;
        bool wifiConnected = false, hotspot = false;
        int wifiStrength = 0;
        int pending = 1;
    };
    auto net = std::make_shared<Net>();
    auto finish = [this, generation, net] {
        if (--net->pending > 0 || generation != m_networkGeneration) {
            return;
        }
        m_networkName = net->networkName;
        m_wifiName = net->wifiName;
        m_wifiConnected = net->wifiConnected;
        m_wifiStrength = net->wifiStrength;
        m_hotspot = net->hotspot;
        m_hotspotConnection = net->hotspotConnection;
        emit networkChanged();
    };
    auto sys = QDBusConnection::systemBus();
    if (!primary.isEmpty()) {
        ++net->pending;
        get(sys, NM, primary, NM_ACTIVE, "Id", this, [net, finish](const QVariant &id) {
            net->networkName = id.toString();
            finish();
        });
    }
    if (m_wifiDevice.isEmpty()) {
        finish();
        return;
    }
    const QString device = m_wifiDevice;
    getAll(sys, NM, device, NM_DEVICE, this, [this, sys, device, net, finish](const QVariantMap &dev) {
        if (dev.value("State").toUInt() != NmDeviceActivated) {
            finish();
            return;
        }
        const QString active = pathOf(dev.value("ActiveConnection"));
        getAll(sys, NM, device, QString(NM_DEVICE) + ".Wireless", this,
               [this, sys, active, net, finish](const QVariantMap &wifi) {
                   if (wifi.value("Mode").toUInt() == NmModeAp) {
                       net->hotspot = true;
                       net->hotspotConnection = active;
                       finish();
                       return;
                   }
                   net->wifiConnected = true;
                   const QString ap = pathOf(wifi.value("ActiveAccessPoint"));
                   auto byId = [this, sys, active, net, finish] {
                       if (active.isEmpty()) {
                           finish();
                           return;
                       }
                       get(sys, NM, active, NM_ACTIVE, "Id", this, [net, finish](const QVariant &id) {
                           net->wifiName = id.toString();
                           finish();
                       });
                   };
                   if (ap.isEmpty()) {
                       byId();
                       return;
                   }
                   getAll(sys, NM, ap, "org.freedesktop.NetworkManager.AccessPoint", this,
                       [net, finish, byId](const QVariantMap &props) {
                           net->wifiStrength = props.value("Strength").toUInt();
                           net->wifiName = QString::fromUtf8(props.value("Ssid").toByteArray());
                           if (net->wifiName.isEmpty()) {
                               byId();
                           } else {
                               finish();
                           }
                       });
               });
    });
}

void System::setWifiEnabled(bool on)
{
    set(QDBusConnection::systemBus(), NM, NM_PATH, NM, "WirelessEnabled", on);
    m_wifiEnabled = on;
    emit networkChanged();
}

void System::setHotspot(bool on)
{
    if (m_wifiDevice.isEmpty() || on == m_hotspot) {
        return;
    }
    if (on) {
        // nmcli makes (or reuses) the "Hotspot" connection with a random
        // WPA2 password, the same one Settings shows and can change.
        QProcess::startDetached("nmcli", {"device", "wifi", "hotspot"});
    } else if (!m_hotspotConnection.isEmpty()) {
        call(QDBusConnection::systemBus(), NM, NM_PATH, NM, "DeactivateConnection",
             {QVariant::fromValue(QDBusObjectPath(m_hotspotConnection))});
    }
    m_hotspot = on;
    emit networkChanged();
}

void System::bluezObjectsChanged()
{
    refreshBluetooth();
}

void System::refreshBluetooth()
{
    const int generation = ++m_bluetoothGeneration;
    auto sys = QDBusConnection::systemBus();
    // Asking a BlueZ that is not running would start it, and on a phone
    // without Bluetooth hardware that start times out after 25 seconds.
    call(sys, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
         {QString(BLUEZ)}, this, [this, generation, sys](const QDBusMessage &owned) {
             if (generation != m_bluetoothGeneration) {
                 return;
             }
             if (!owned.arguments().value(0).toBool()) {
                 setAdapter(QString());
                 return;
             }
             call(sys, BLUEZ, "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects", {}, this,
                  [this, generation](const QDBusMessage &reply) {
                      if (generation != m_bluetoothGeneration) {
                          return;
                      }
                      QString adapter;
                      bool powered = false;
                      bool connected = false;
                      if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
                          // a{oa{sa{sv}}}
                          const QDBusArgument arg = reply.arguments().first().value<QDBusArgument>();
                          arg.beginMap();
                          while (!arg.atEnd()) {
                              QDBusObjectPath path;
                              QMap<QString, QVariantMap> ifaces;
                              arg.beginMapEntry();
                              arg >> path >> ifaces;
                              arg.endMapEntry();
                              if (ifaces.value("org.bluez.Device1").value("Connected").toBool()) {
                                  connected = true;
                              }
                              if (adapter.isEmpty() && ifaces.contains("org.bluez.Adapter1")) {
                                  adapter = path.path();
                                  powered = ifaces.value("org.bluez.Adapter1").value("Powered").toBool();
                              }
                          }
                          arg.endMap();
                      }
                      setAdapter(adapter);
                      m_bluetooth = !adapter.isEmpty() && powered;
                      m_bluetoothConnected = m_bluetooth && connected;
                      emit bluetoothChanged();
                  }, false);
         });
}

void System::setAdapter(const QString &adapter)
{
    auto sys = QDBusConnection::systemBus();
    if (adapter != m_btAdapter) {
        if (!m_btAdapter.isEmpty()) {
            sys.disconnect(BLUEZ, m_btAdapter, PROPS, "PropertiesChanged", this,
                           SLOT(adapterPropertiesChanged(QString, QVariantMap, QStringList)));
        }
        m_btAdapter = adapter;
        if (!m_btAdapter.isEmpty()) {
            sys.connect(BLUEZ, m_btAdapter, PROPS, "PropertiesChanged", this,
                        SLOT(adapterPropertiesChanged(QString, QVariantMap, QStringList)));
        }
    }
    if (adapter.isEmpty() && m_bluetooth) {
        m_bluetooth = false;
    }
    emit bluetoothChanged();
}

void System::adapterPropertiesChanged(const QString &iface, const QVariantMap &changed, const QStringList &)
{
    if (iface == "org.bluez.Adapter1" && changed.contains("Powered")) {
        m_bluetooth = changed.value("Powered").toBool();
        emit bluetoothChanged();
    }
}

void System::setBluetoothEnabled(bool on)
{
    if (m_btAdapter.isEmpty()) {
        return;
    }
    // A soft-blocked radio cannot be powered, so lift the block first, the
    // way GNOME's own Bluetooth switch does.
    set(QDBusConnection::sessionBus(), RFKILL, "/org/gnome/SettingsDaemon/Rfkill", RFKILL,
        "BluetoothAirplaneMode", !on);
    set(QDBusConnection::systemBus(), BLUEZ, m_btAdapter, "org.bluez.Adapter1", "Powered", on);
    m_bluetooth = on;
    emit bluetoothChanged();
}

void System::findBacklight()
{
    QDir dir("/sys/class/backlight");
    const auto entries = dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot);
    if (!entries.isEmpty()) {
        m_backlight = entries.first();
        QFile max(dir.filePath(m_backlight + "/max_brightness"));
        QFile cur(dir.filePath(m_backlight + "/brightness"));
        if (max.open(QIODevice::ReadOnly) && cur.open(QIODevice::ReadOnly)) {
            m_backlightMax = max.readAll().trimmed().toInt();
            if (m_backlightMax > 0) {
                m_brightness = cur.readAll().trimmed().toInt() * 100 / m_backlightMax;
            }
        }
    }
    QDir leds("/sys/class/leds");
    for (const QString &led : leds.entryList(QDir::Dirs | QDir::NoDotAndDotDot)) {
        if (led.contains("flash") || led.contains("torch")) {
            m_torchLed = led;
            QFile max(leds.filePath(led + "/max_brightness"));
            if (max.open(QIODevice::ReadOnly)) {
                m_torchMax = max.readAll().trimmed().toInt();
            }
            break;
        }
    }
}

void System::setLed(const QString &subsystem, const QString &name, uint value)
{
    // logind lets the active session set backlight and LED brightness
    // without any privileges.
    call(QDBusConnection::systemBus(), LOGIN1, LOGIN1_SESSION, "org.freedesktop.login1.Session",
         "SetBrightness", {subsystem, name, value});
}

void System::setBrightness(int percent)
{
    applyBrightness(percent);
    emit brightnessChosen(m_brightness);
}

void System::setAdaptiveBrightness(int percent)
{
    applyBrightness(percent);
}

bool System::adaptiveBrightness() const
{
    return m_settings.value("display/adaptiveBrightness", true).toBool();
}

int System::adaptiveOffset() const
{
    return m_settings.value("display/adaptiveOffset", 0).toInt();
}

void System::setAdaptiveOffset(int percent)
{
    m_settings.setValue("display/adaptiveOffset", qBound(-60, percent, 60));
}

void System::applyBrightness(int percent)
{
    percent = qBound(1, percent, 100);
    m_brightness = percent;
    if (!m_backlight.isEmpty() && m_backlightMax > 0 && !m_dimmed) {
        if (m_dimRamp) {
            m_dimRamp->stop();
        }
        m_shownBacklight = int(percent * m_backlightMax / 100);
        setLed("backlight", m_backlight, uint(m_shownBacklight));
    }
    emit brightnessChanged();
}

void System::setAodBacklight(bool on)
{
    if (m_backlight.isEmpty() || m_backlightMax <= 0) {
        return;
    }
    if (m_dimRamp) {
        m_dimRamp->stop();
    }
    const int level = on ? qMax(1, m_backlightMax * 2 / 100) : qMax(1, m_brightness * m_backlightMax / 100);
    m_shownBacklight = level;
    setLed("backlight", m_backlight, uint(level));
}

void System::setDimmed(bool dimmed)
{
    if (dimmed == m_dimmed) {
        return;
    }
    m_dimmed = dimmed;
    if (m_backlight.isEmpty() || m_backlightMax <= 0) {
        return;
    }
    // Behaviour spec: down to 30% of the level the person chose over
    // 400 ms, and back in 150 ms at a touch. A step per frame or so is
    // smooth enough for a backlight, and each is one logind call.
    const int full = qMax(1, m_brightness * m_backlightMax / 100);
    const int target = dimmed ? qMax(1, full * 30 / 100) : full;
    if (!m_dimRamp) {
        m_dimRamp = new QVariantAnimation(this);
        m_dimRamp->setEasingCurve(QEasingCurve::OutCubic);
        connect(m_dimRamp, &QVariantAnimation::valueChanged, this, [this](const QVariant &v) {
            const int level = v.toInt();
            if (level != m_shownBacklight) {
                m_shownBacklight = level;
                setLed("backlight", m_backlight, uint(level));
            }
        });
    }
    m_dimRamp->stop();
    m_dimRamp->setStartValue(m_shownBacklight > 0 ? m_shownBacklight : full);
    m_dimRamp->setEndValue(target);
    m_dimRamp->setDuration(dimmed ? 400 : 150);
    m_dimRamp->start();
}

void System::setTorch(bool on)
{
    if (m_torchLed.isEmpty()) {
        return;
    }
    setLed("leds", m_torchLed, on ? uint(m_torchMax) : 0);
    m_torch = on;
    emit torchChanged();
}

// pipewire-pulse reports every sink change, which covers the volume keys,
// Settings and apps alike, so the volume is read only when it has changed.
void System::watchAudio()
{
    m_volumeDebounce.setSingleShot(true);
    m_volumeDebounce.setInterval(60);
    connect(&m_volumeDebounce, &QTimer::timeout, this, &System::refreshVolume);
    connect(&m_audioEvents, &QProcess::readyReadStandardOutput, this, [this] {
        const QByteArray out = m_audioEvents.readAllStandardOutput();
        m_audioRestarts = 0;
        // Only the sinks and the server (a new default sink). "sink-input"
        // is every stream starting, pausing or changing, many a second while
        // music plays, and each read starts a wpctl.
        if (out.contains("on sink #") || out.contains("on server")) {
            m_volumeDebounce.start();
        }
    });
    // pactl exits when it cannot reach the sound server (it starts after the
    // shell at login, and restarts with the session's audio). Listen again
    // with a growing pause, so a sound server that is gone for good costs a
    // wakeup a minute at most.
    connect(&m_audioEvents, &QProcess::finished, this, [this] {
        const int wait = qMin(60000, 1000 << qMin(m_audioRestarts++, 6));
        QTimer::singleShot(wait, this, &System::startAudioEvents);
    });
    connect(&m_audioEvents, &QProcess::errorOccurred, this, [this](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart) {
            qWarning("pactl is missing; the volume shown will not follow changes made elsewhere");
        }
    });
    connect(&m_audioEvents, &QProcess::started, this, &System::refreshVolume);
    startAudioEvents();
}

void System::startAudioEvents()
{
    if (m_audioEvents.state() == QProcess::NotRunning) {
        m_audioEvents.start("pactl", {"subscribe"});
    }
}

void System::refreshVolume()
{
    if (m_volumeRead) {
        m_volumeAgain = true;
        return;
    }
    m_volumeRead = new QProcess(this);
    connect(m_volumeRead, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        const QString out = QString::fromUtf8(m_volumeRead->readAllStandardOutput());
        m_volumeRead->deleteLater();
        m_volumeRead = nullptr;
        if (status == QProcess::NormalExit && code == 0) {
            const auto m = QRegularExpression("Volume: ([0-9.]+)").match(out);
            const bool has = m.hasMatch();
            const int v = has ? qRound(m.captured(1).toDouble() * 100) : m_volume;
            const bool mute = has && out.contains("[MUTED]");
            // The shell's own recent changes are still on their way through the
            // sound server; reading them back now would drag the slider back.
            const bool settling = m_volumeWrite || (m_volumeSetAt.isValid() && m_volumeSetAt.elapsed() < 500);
            if (has != m_hasVolume || (v != m_volume && !settling) || mute != m_muted) {
                m_hasVolume = has;
                if (!settling) {
                    m_volume = qBound(0, v, 100);
                }
                m_muted = mute;
                emit volumeChanged();
            }
        }
        if (m_volumeAgain) {
            m_volumeAgain = false;
            refreshVolume();
        }
    });
    connect(m_volumeRead, &QProcess::errorOccurred, this, [this](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart && m_volumeRead) {
            m_volumeRead->deleteLater();
            m_volumeRead = nullptr;
        }
    });
    m_volumeRead->start("wpctl", {"get-volume", "@DEFAULT_AUDIO_SINK@"});
}

void System::setVolume(int percent)
{
    m_volume = qBound(0, percent, 100);
    m_volumeSetAt.start();
    writeVolume();
    if (m_muted && m_volume > 0) {
        setMuted(false);
        return;
    }
    emit volumeChanged();
}

// A slider drag asks for a new volume every frame. Only one wpctl runs at a
// time and it always carries the newest value, so the sound server is never
// buried in processes and a late one can never set an old level.
void System::writeVolume()
{
    if (m_volumeWrite) {
        m_volumeWriteAgain = true;
        return;
    }
    m_volumeWrite = new QProcess(this);
    connect(m_volumeWrite, &QProcess::finished, this, [this]() {
        m_volumeWrite->deleteLater();
        m_volumeWrite = nullptr;
        if (m_volumeWriteAgain) {
            m_volumeWriteAgain = false;
            writeVolume();
        }
    });
    connect(m_volumeWrite, &QProcess::errorOccurred, this, [this](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart && m_volumeWrite) {
            m_volumeWrite->deleteLater();
            m_volumeWrite = nullptr;
        }
    });
    // Settings > Accessibility > Left and right balance (style.conf
    // audio/balance, 50 centred): off centre, one side is turned down by
    // setting the channels apart, which wpctl cannot do.
    const int balance = qBound(0, QSettings(QStringLiteral("wildos"), QStringLiteral("style")).value("audio/balance", 50).toInt(), 100);
    if (balance == 50) {
        m_volumeWrite->start("wpctl", {"set-volume", "@DEFAULT_AUDIO_SINK@",
                                       QString::number(m_volume / 100.0, 'f', 2)});
    } else {
        const int left = qRound(m_volume * qMin(1.0, (100 - balance) / 50.0));
        const int right = qRound(m_volume * qMin(1.0, balance / 50.0));
        m_volumeWrite->start("pactl", {"set-sink-volume", "@DEFAULT_SINK@", QString::number(left) + "%",
                                       QString::number(right) + "%"});
    }
}

void System::setMuted(bool on)
{
    m_muted = on;
    QProcess::startDetached("wpctl", {"set-mute", "@DEFAULT_AUDIO_SINK@", on ? "1" : "0"});
    emit volumeChanged();
}

void System::volumeKey(int direction)
{
    if (direction == 0) {
        setMuted(!m_muted);
        return;
    }
    // 16 steps from silent to full, as on most phones.
    const int step = 100 / 16 + 1;
    setVolume(direction > 0 ? qMin(100, m_volume + step) : qMax(0, m_volume - step));
}

void System::refreshRinger()
{
    const QString profile = m_ringerSetting->value().toString();
    const QString mode = profile == "silent" ? "silent" : profile == "quiet" ? "vibrate" : "ring";
    if (mode != m_ringer) {
        m_ringer = mode;
        emit ringerChanged();
    }
}

void System::setRinger(const QString &mode)
{
    // feedbackd's profiles: full rings and vibrates, quiet only vibrates,
    // silent does neither.
    const QString profile = mode == "silent" ? "silent" : mode == "vibrate" ? "quiet" : "full";
    m_ringerSetting->set(profile);
    m_ringer = mode == "silent" || mode == "vibrate" ? mode : QStringLiteral("ring");
    emit ringerChanged();
}

void System::refreshMotion()
{
    const QVariant v = m_motionSetting->value();
    const bool reduced = v.isValid() && !v.toBool();
    if (reduced != m_reducedMotion) {
        m_reducedMotion = reduced;
        emit settingsChanged();
    }
}

void System::watchSettings()
{
    // Settings writes shell.conf from its own process. QSettings replaces
    // the file on every write, so watch the directory too and re-add the
    // file each time.
    const QString file = m_settings.fileName();
    const QString dir = QFileInfo(file).absolutePath();
    QDir().mkpath(dir);
    m_settingsWatcher.addPath(dir);
    if (QFile::exists(file)) {
        m_settingsWatcher.addPath(file);
    }
    m_settingsDebounce.setSingleShot(true);
    m_settingsDebounce.setInterval(150);
    connect(&m_settingsDebounce, &QTimer::timeout, this, &System::settingsFileChanged);
    connect(&m_settingsWatcher, &QFileSystemWatcher::fileChanged, &m_settingsDebounce, qOverload<>(&QTimer::start));
    connect(&m_settingsWatcher, &QFileSystemWatcher::directoryChanged, &m_settingsDebounce, qOverload<>(&QTimer::start));
}

void System::settingsFileChanged()
{
    const QString file = m_settings.fileName();
    if (QFile::exists(file) && !m_settingsWatcher.files().contains(file)) {
        m_settingsWatcher.addPath(file);
    }
    m_settings.sync();
    emit settingsChanged();
}

bool System::rotationLocked() const { return m_settings.value("rotationLocked", true).toBool(); }
bool System::cameraAllowed() const { return m_settings.value("privacy/camera", true).toBool(); }
bool System::microphoneAllowed() const { return m_settings.value("privacy/microphone", true).toBool(); }
bool System::locationAllowed() const { return m_settings.value("privacy/location", false).toBool(); }
bool System::doNotDisturb() const { return m_settings.value("doNotDisturb", false).toBool(); }

void System::setShellValue(const QString &key, bool on)
{
    m_settings.setValue(key, on);
    m_settings.sync();
    emit settingsChanged();
}

void System::setRotationLocked(bool on) { setShellValue("rotationLocked", on); }
void System::setCameraAllowed(bool on) { setShellValue("privacy/camera", on); }
void System::setMicrophoneAllowed(bool on) { setShellValue("privacy/microphone", on); }
void System::setLocationAllowed(bool on) { setShellValue("privacy/location", on); }
void System::setDoNotDisturb(bool on) { setShellValue("doNotDisturb", on); }

void System::setLocked(bool locked)
{
    call(QDBusConnection::systemBus(), LOGIN1, LOGIN1_SESSION, "org.freedesktop.login1.Session",
         "SetLockedHint", {locked});
}

void System::noteFirstFrame(QQuickWindow *window)
{
    if (!window)
        return;
    connect(window, &QQuickWindow::frameSwapped, this, [this] {
        QFile shown(QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation)
                    + QStringLiteral("/wild-shell-shown"));
        shown.open(QIODevice::WriteOnly);
        emit firstFrameShown();
    }, static_cast<Qt::ConnectionType>(Qt::QueuedConnection | Qt::SingleShotConnection));
}

void System::powerOff()
{
    call(QDBusConnection::systemBus(), LOGIN1, "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
         "PowerOff", {true});
}

void System::reboot()
{
    call(QDBusConnection::systemBus(), LOGIN1, "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
         "Reboot", {true});
}

void System::readVpn(const QVariant &activeConnections)
{
    const auto connections = pathList(activeConnections);
    auto found = std::make_shared<bool>(false);
    auto pending = std::make_shared<int>(connections.size());
    const int generation = m_networkGeneration;
    auto done = [this, found, pending, generation] {
        if (--*pending > 0 || generation != m_networkGeneration) {
            return;
        }
        if (*found != m_vpn) {
            m_vpn = *found;
            emit networkChanged();
        }
    };
    if (connections.isEmpty()) {
        ++*pending;
        done();
        return;
    }
    for (const QDBusObjectPath &c : connections) {
        get(QDBusConnection::systemBus(), NM, c.path(), NM_ACTIVE, "Type", this, [found, done](const QVariant &type) {
            const QString t = type.toString();
            if (t == "vpn" || t == "wireguard") {
                *found = true;
            }
            done();
        });
    }
}

void System::locationPropertiesChanged()
{
    readLocationInUse();
}

void System::readLocationInUse()
{
    get(QDBusConnection::systemBus(), "org.freedesktop.GeoClue2", "/org/freedesktop/GeoClue2/Manager",
        "org.freedesktop.GeoClue2.Manager", "InUse", this, [this](const QVariant &inUse) {
            if (inUse.toBool() != m_locationInUse) {
                m_locationInUse = inUse.toBool();
                emit inUseChanged();
            }
        });
}

// Something holds a camera (apps open /dev/video* themselves) or a capture
// PCM (PipeWire opens one only while something records; WirePlumber closes
// idle devices). The scan reads symlinks in /proc, off the UI thread.
void System::scanDevicesInUse()
{
    auto *watcher = new QFutureWatcher<QPair<bool, bool>>(this);
    connect(watcher, &QFutureWatcher<QPair<bool, bool>>::finished, this, [this, watcher] {
        const auto r = watcher->result();
        watcher->deleteLater();
        if (r.first != m_cameraInUse || r.second != m_microphoneInUse) {
            m_cameraInUse = r.first;
            m_microphoneInUse = r.second;
            emit inUseChanged();
        }
    });
    watcher->setFuture(QtConcurrent::run([] {
        // Raw strings: in a plain literal "\d" is just "d", and neither
        // pattern ever matched, so the privacy dots never came on.
        static const QRegularExpression video(QStringLiteral(R"(^/dev/video\d+$)"));
        static const QRegularExpression capture(QStringLiteral(R"(^/dev/snd/pcmC\d+D\d+c$)"));
        bool camera = false, mic = false;
        const QDir proc(QStringLiteral("/proc"));
        for (const QString &pid : proc.entryList(QDir::Dirs | QDir::NoDotAndDotDot)) {
            if (pid.isEmpty() || !pid.at(0).isDigit()) {
                continue;
            }
            const QDir fds(QStringLiteral("/proc/%1/fd").arg(pid));
            for (const QFileInfo &fd : fds.entryInfoList(QDir::Files | QDir::System | QDir::NoDotAndDotDot)) {
                const QString target = fd.symLinkTarget();
                if (!camera && video.match(target).hasMatch()) {
                    camera = true;
                } else if (!mic && capture.match(target).hasMatch()) {
                    mic = true;
                }
            }
            if (camera && mic) {
                break;
            }
        }
        return qMakePair(camera, mic);
    }));
}

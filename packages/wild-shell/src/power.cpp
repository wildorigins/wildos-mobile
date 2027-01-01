#include "power.h"

#include "rotation.h"

#include "appscope.h"
#include "calls.h"
#include "dbusasync.h"
#include "gsetting.h"
#include "idle.h"
#include "media.h"
#include "proximity.h"
#include "screensaver.h"
#include "shellstate.h"
#include "system.h"
#include "windowcontrol.h"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDir>
#include <QFile>
#include <QLoggingCategory>
#include <QRegularExpression>
#include <QDateTime>
#include <QSaveFile>
#include <QStandardPaths>

#include <ctime>
#include <memory>

using namespace DBusAsync;

Q_LOGGING_CATEGORY(lcPower, "wild.shell.power", QtInfoMsg)

static const char *LOGIN1 = "org.freedesktop.login1";
static const char *LOGIN1_PATH = "/org/freedesktop/login1";
static const char *LOGIN1_MANAGER = "org.freedesktop.login1.Manager";
static const char *SESSION_MANAGER = "org.gnome.SessionManager";
static const char *SESSION_PATH = "/org/gnome/SessionManager";

// gnome-session's inhibit flag for "the session is not idle". Apps reach it
// through org.freedesktop.ScreenSaver (gsd-screensaver-proxy), GTK's
// gtk_application_inhibit, or a Wayland idle inhibitor, which the
// compositor forwards to org.freedesktop.ScreenSaver.
static constexpr uint InhibitIdle = 8;
static constexpr uint InhibitSuspend = 4;

// The dim warning (behaviour spec, Screen timeout and dimming): 5 s before
// the screen goes off, 3 s for the shortest timeouts, the lock screen's
// 10 s among them.
static int dimMs(int timeoutMs) { return timeoutMs <= 15000 ? 3000 : 5000; }

// The lock screen goes dark after 10 s if nobody touches it, as on both
// Android and iOS; one a notification lit, after 8 s.
static constexpr int LockScreenTimeoutMs = 10000;
static constexpr int NotificationWakeMs = 8000;
// Never a hard cut to black.
static constexpr int FadeOffMs = 250;
// The PIN is needed again after this long without it, grace period or not.
static constexpr qint64 PinMaxAgeMs = 48LL * 3600 * 1000;
// Where the touch driver hears whether to wait for a tap with the panel off:
// a tap_to_wake file on each touchscreen of the fts driver (Pixel 6, gs101
// kernel patch 0008) or of rmi4 (OnePlus 6T, sdm845 patch 0005); udev lets
// the session user write it. None, nothing written.
static QStringList tapToWakeControls()
{
    QStringList files;
    const struct { const char *driver; const char *pattern; } drivers[] = {
        {"/sys/bus/spi/drivers/fts", "spi*"},
        {"/sys/bus/rmi4/drivers/rmi4_physical", "rmi4-*"},
    };
    for (const auto &d : drivers) {
        const QDir drv(QString::fromLatin1(d.driver));
        const QStringList devs = drv.entryList({QString::fromLatin1(d.pattern)}, QDir::Dirs | QDir::NoDotAndDotDot);
        for (const QString &dev : devs) {
            const QString f = drv.filePath(dev + QStringLiteral("/tap_to_wake"));
            if (QFile::exists(f)) {
                files << f;
            }
        }
    }
    return files;
}

// Whether the last wake from suspend came from the touch controller's
// interrupt (the fts or rmi4_i2c line in /proc/interrupts), as the kernel records it in
// pm_wakeup_irq; it clears that at each suspend, so an old wake never counts.
static bool touchWokeUs()
{
    QFile last(QStringLiteral("/sys/power/pm_wakeup_irq"));
    if (!last.open(QIODevice::ReadOnly)) {
        return false;
    }
    bool ok = false;
    const int irq = last.readAll().trimmed().toInt(&ok);
    QFile interrupts(QStringLiteral("/proc/interrupts"));
    if (!ok || !interrupts.open(QIODevice::ReadOnly)) {
        return false;
    }
    for (const QByteArray &line : interrupts.readAll().split('\n')) {
        const QList<QByteArray> fields = line.simplified().split(' ');
        if (fields.size() > 2 && (fields.last() == "fts" || fields.last() == "rmi4_i2c")
            && fields.first() == QByteArray::number(irq) + ':') {
            return true;
        }
    }
    return false;
}

// A held volume key steps every 80 ms after the first 400 ms.
static constexpr int RepeatDelayMs = 400;
static constexpr int RepeatMs = 80;
// The input that wakes an emulator's screen waits this long for a volume
// key that came with it, which must leave the screen off. The compositor
// sends the key right behind the idle notification, in the same flush;
// any longer and the second tap of a double tap lands on the lock screen
// as one of its own, which turns the screen off again.
static constexpr int WakeByInputMs = 10;
// Emulator wake on input: how long input must stop, once the screen is off,
// before the next input wakes it (so the touch that turned it off does not).
static constexpr int WakeArmMs = 500;

// Time for what woke the phone (a notification's sound, a sync that the
// network was waiting for) to finish before it sleeps again.
static constexpr int SuspendAfterMs = 10000;

// Android's: long press 500 ms, a second press within 300 ms for the camera
// (GestureLauncherService), and 150 ms between the two keys of a chord
// (KeyCombinationManager).
static constexpr int HoldMs = 500;
static constexpr int DoublePressMs = 300;
static constexpr int ChordMs = 150;

Power::Power(System *system, ScreenSaver *screensaver, Media *media, Calls *calls,
             ShellState *shellState, QObject *parent)
    : QObject(parent)
    , m_system(system)
    , m_screensaver(screensaver)
    , m_media(media)
    , m_calls(calls)
    , m_proximity(new Proximity(this))
    , m_shellState(shellState)
    , m_settings("wildos", "shell")
    , m_lockState("wildos", "wild-shell")
{
    m_idle = new IdleNotifier;
    m_idle->setParent(this);
    m_output = new OutputPowerManager;
    m_output->setParent(this);
    connect(m_idle, &QWaylandClientExtension::activeChanged, this, &Power::rearmIdle);

    // The same key the Settings app's "Screen turns off" writes.
    m_idleDelay = new GSetting("org.gnome.desktop.session", "idle-delay", this);
    connect(m_idleDelay, &GSetting::changed, this, [this] {
        qCInfo(lcPower, "screen timeout %d s", screenTimeout());
        emit screenTimeoutChanged();
        rearmIdle();
    });

    m_offTimer.setSingleShot(true);
    connect(&m_offTimer, &QTimer::timeout, this, &Power::goOff);
    m_suspendTimer.setSingleShot(true);
    m_suspendTimer.setInterval(SuspendAfterMs);
    connect(&m_suspendTimer, &QTimer::timeout, this, &Power::suspend);

    m_holdTimer.setSingleShot(true);
    m_holdTimer.setInterval(HoldMs);
    connect(&m_holdTimer, &QTimer::timeout, this, [this] {
        qCInfo(lcPower, "power key held: power menu");
        m_powerUsed = true;
        m_lastPress.invalidate();
        turnScreenOn();
        emit powerMenuRequested();
    });
    m_volumeDownDelay.setSingleShot(true);
    m_volumeDownDelay.setInterval(ChordMs);
    connect(&m_volumeDownDelay, &QTimer::timeout, this, [this] { volumeStep(-1, false); });
    connect(&m_volumeRepeat, &QTimer::timeout, this, [this] {
        if (m_volumeHeld == 0) {
            m_volumeRepeat.stop();
            return;
        }
        m_volumeRepeat.setInterval(RepeatMs);
        volumeStep(m_volumeHeld, true);
    });
    m_wakeByInput.setSingleShot(true);
    m_wakeByInput.setInterval(WakeByInputMs);
    connect(&m_wakeByInput, &QTimer::timeout, this, [this] {
        if (m_screenOn) {
            return;
        }
        if (m_volumeWhileOff.isValid() && m_volumeWhileOff.elapsed() < 400) {
            rearmIdle();
            return;
        }
        qCInfo(lcPower, "input while off, waking (emulator)");
        m_wokeByInput.start();
        turnScreenOn();
        // The rest of that touch (a double tap's second tap) is the same
        // gesture, not a tap on the lock screen.
        emit tapWoke();
    });
    m_fadeTimer.setSingleShot(true);
    m_fadeTimer.setInterval(FadeOffMs);
    connect(&m_fadeTimer, &QTimer::timeout, this, &Power::finishOff);
    m_graceTimer.setSingleShot(true);
    connect(&m_graceTimer, &QTimer::timeout, this, &Power::checkGrace);
    m_lockAfterKey.setSingleShot(true);
    m_lockAfterKey.setInterval(DoublePressMs);
    connect(&m_lockAfterKey, &QTimer::timeout, this, [this] { m_screensaver->setLocked(true); });

    // The lock screen has its own, shorter timeout.
    connect(m_screensaver, &ScreenSaver::lockedChanged, this, &Power::rearmIdle);
    // Wake reasons that come and go while the screen is off.
    connect(m_media, &Media::changed, this, &Power::considerSuspend);
    connect(m_calls, &Calls::changed, this, &Power::considerSuspend);
    connect(m_calls, &Calls::changed, this, [this] {
        if (!m_calls->ringing()) {
            m_ringSilenced = false;
        }
        // At the ear the proximity sensor turns the screen off, so a cheek
        // presses nothing; without one a call keeps the screen on, as one
        // on speaker does everywhere.
        m_proximity->hold(m_calls->active());
        if (m_calls->active() != m_callKeepsOn) {
            m_callKeepsOn = m_calls->active();
            if (m_screenOn) {
                rearmIdle();
            }
        }
    });
    connect(m_proximity, &Proximity::nearChanged, this, [this] {
        const bool near = m_proximity->near() && m_calls->active();
        if (near && m_screenOn && !m_earBlank) {
            qCInfo(lcPower, "held to the ear: screen off");
            m_earBlank = true;
            setScreen(false);
        } else if (!near && m_earBlank) {
            m_earBlank = false;
            if (!m_screenOn) {
                qCInfo(lcPower, "away from the ear: screen on");
                setScreen(true);
            }
        }
    });
    connect(m_system, &System::batteryChanged, this, &Power::considerSuspend);
    connect(m_system, &System::settingsChanged, this, &Power::readSettings);
    // An incoming call lights the screen, as on every phone.
    connect(m_calls, &Calls::incoming, this, &Power::turnScreenOn);
    connect(m_screensaver, &ScreenSaver::wakeRequested, this, &Power::turnScreenOn);
    connect(m_screensaver, &ScreenSaver::sleepRequested, this, &Power::turnScreenOff);

    auto sys = QDBusConnection::systemBus();
    sys.connect(LOGIN1, LOGIN1_PATH, LOGIN1_MANAGER, "PrepareForSleep", this, SLOT(prepareForSleep(bool)));

    auto session = QDBusConnection::sessionBus();
    session.connect(SESSION_MANAGER, SESSION_PATH, SESSION_MANAGER, "InhibitorAdded", this,
                    SLOT(inhibitorsChanged()));
    session.connect(SESSION_MANAGER, SESSION_PATH, SESSION_MANAGER, "InhibitorRemoved", this,
                    SLOT(inhibitorsChanged()));
    inhibitorsChanged();

    // The power key is the shell's: without this lock logind would act on
    // it (by default, power off) whenever gnome-settings-daemon is not
    // holding it.
    call(sys, LOGIN1, LOGIN1_PATH, LOGIN1_MANAGER, "Inhibit",
         {QStringLiteral("handle-power-key"), QStringLiteral("Wild OS shell"),
          QStringLiteral("The power key turns the screen off and on"), QStringLiteral("block")},
         this, [this](const QDBusMessage &reply) {
             if (reply.type() == QDBusMessage::ReplyMessage) {
                 m_powerKeyLock = reply.arguments().value(0).value<QDBusUnixFileDescriptor>();
             } else {
                 qCWarning(lcPower, "could not take the power key from logind: %s",
                           qPrintable(reply.errorMessage()));
             }
         });

    if (m_shellState->isActive()) {
        takePowerKey();
    }
    connect(m_shellState, &QWaylandClientExtension::activeChanged, this, [this] {
        if (m_shellState->isActive()) {
            takePowerKey();
        }
    });

    // Restarted from the power menu into safe mode: this one start leaves
    // the Store's apps off. wild-apps refuses to run them while either the
    // token or the runtime file is there, so nothing slips in before the
    // shell is up.
    const QString config = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) + "/wildos";
    const QString runtime = QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation) + "/wildos";
    if (QFile::exists(config + "/safe-mode-next")) {
        m_safeMode = true;
        QDir().mkpath(runtime);
        QFile mark(runtime + "/safe-mode");
        if (mark.open(QIODevice::WriteOnly)) {
            mark.close();
        }
        QFile::remove(config + "/safe-mode-next");
        qCInfo(lcPower, "safe mode: Store apps stay off until the next restart");
    }
    applyTapToWake();

    setScreen(true);
    // The trace starts with the screen's state, which tests read back.
    qCInfo(lcPower, "screen on");
}

Power::~Power() = default;

int Power::screenTimeout() const
{
    const QVariant v = m_idleDelay->value();
    return v.isValid() ? int(v.toUInt()) : 30;
}

void Power::readSettings()
{
    m_settings.sync();
    considerSuspend();
    applyTapToWake();
    emit settingsChanged();
}

void Power::tapToWake()
{
    // The key is input too: on emulator images it must not wake the screen
    // by itself when the setting is off.
    m_volumeWhileOff.start();
    m_wakeByInput.stop();
    if (m_screenOn) {
        return;
    }
    if (!m_settings.value("power/tapToWake", true).toBool()) {
        qCInfo(lcPower, "tap to wake is off: ignored");
        return;
    }
    // In a pocket or a bag the touchscreen sees taps nobody made; the
    // proximity sensor tells (Settings: Prevent accidental touches).
    if (m_settings.value("power/pocket", true).toBool() && m_proximity->available()) {
        m_proximity->check([this](bool near) {
            if (m_screenOn) {
                return;
            }
            if (near) {
                qCInfo(lcPower, "tap with the sensor covered: ignored");
                return;
            }
            qCInfo(lcPower, "tap, waking");
            turnScreenOn();
            emit tapWoke();
        });
        return;
    }
    qCInfo(lcPower, "tap, waking");
    turnScreenOn();
    emit tapWoke();
}

void Power::applyTapToWake()
{
    const int on = m_settings.value("power/tapToWake", true).toBool() ? 1 : 0;
    if (on == m_tapToWakeWritten) {
        return;
    }
    for (const QString &path : tapToWakeControls()) {
        QFile control(path);
        if (control.open(QIODevice::WriteOnly)) {
            control.write(on ? "1" : "0");
            m_tapToWakeWritten = on;
        }
    }
}

bool Power::pinToPowerOff() const
{
    return m_settings.value("power/pinToPowerOff", false).toBool();
}

int Power::lockAfterMs() const
{
    return qMax(0, m_settings.value("power/lockAfter", 5).toInt()) * 1000;
}

// The boot clock counts a suspend; the monotonic one does not.
qint64 Power::bootMs()
{
    timespec ts{};
    clock_gettime(CLOCK_BOOTTIME, &ts);
    return qint64(ts.tv_sec) * 1000 + ts.tv_nsec / 1000000;
}

// After a restart and after Lockdown the phone is locked already; this is
// the case left: the PIN not used for 48 hours.
bool Power::pinRequiredRegardless() const
{
    const qint64 at = m_lockState.value("lock/pinUsedAt", 0).toLongLong();
    return at <= 0 || QDateTime::currentMSecsSinceEpoch() - at > PinMaxAgeMs;
}

void Power::pinUsed(int length)
{
    m_lockState.setValue("lock/pinUsedAt", QDateTime::currentMSecsSinceEpoch());
    if (length >= 4 && pinLength() == 0 && lockType() == QLatin1String("pin")) {
        m_settings.setValue("lock/pinLength", length);
        emit settingsChanged();
    }
}

void Power::setPinPadShown(bool shown)
{
    if (shown == m_pinPadShown) {
        return;
    }
    m_pinPadShown = shown;
    emit pinPadShownChanged();
    rearmIdle();
}

void Power::setCameraInFront(bool front)
{
    if (front == m_cameraInFront) {
        return;
    }
    m_cameraInFront = front;
    emit cameraInFrontChanged();
    if (m_screenOn) {
        rearmIdle();
    }
}

void Power::setPowerMenuShown(bool shown)
{
    if (shown == m_powerMenuShown) {
        return;
    }
    m_powerMenuShown = shown;
    emit powerMenuShownChanged();
}

void Power::takePowerKey()
{
    if (m_keys) {
        return;
    }
    m_keys = new KeyGrabber(m_shellState->get_keyboard_event(),
                            {QStringLiteral("XF86PowerOff"), QStringLiteral("XF86WakeUp")});
    m_keys->setParent(this);
    connect(m_keys, &KeyGrabber::activated, this, [this](const QString &name) {
        if (name == QLatin1String("XF86PowerOff")) {
            powerPressed();
        } else if (name == QLatin1String("XF86WakeUp")) {
            tapToWake();
        }
    });
    connect(m_keys, &KeyGrabber::released, this, [this](const QString &name) {
        if (name == QLatin1String("XF86PowerOff")) {
            powerReleased();
        }
    });
    m_shellState->setKeyFilter([this](const QString &name, bool pressed) { return keyFilter(name, pressed); });
}

// One idle watch at a time, for the moment the screen should start to dim.
// A new watch also starts its count again, which is what a change of
// timeout or of lock state should do.
void Power::rearmIdle()
{
    delete m_watch;
    m_watchMs = 0;
    if (!m_screenOn) {
        if (m_wakeOnInput) {
            // Idle notifications report resumed only after an idle, so a
            // short one: the first input after it turns the screen on.
            m_watch = m_idle->watch(WakeArmMs, this);
            if (m_watch) {
                connect(m_watch, &IdleNotification::resumed, &m_wakeByInput, qOverload<>(&QTimer::start));
            }
        }
        return;
    }
    int timeoutMs = screenTimeout() * 1000;
    if (m_screensaver->locked() && timeoutMs > 0) {
        timeoutMs = qMin(timeoutMs, LockScreenTimeoutMs);
    }
    if (m_notificationWake && timeoutMs > 0) {
        timeoutMs = NotificationWakeMs;
    }
    // The PIN pad goes back to the lock screen after 15 s of its own
    // (LockScreen.qml), and the lock screen's 10 s count from there.
    if ((m_screensaver->locked() && m_pinPadShown) || m_cameraInFront || m_callKeepsOn) {
        timeoutMs = 0;
    }
    if (timeoutMs <= 0) {
        active();
        return;
    }
    m_watchMs = timeoutMs;
    m_watch = m_idle->watch(timeoutMs - dimMs(timeoutMs), this);
    if (m_watch) {
        connect(m_watch, &IdleNotification::idled, this, &Power::idled);
        connect(m_watch, &IdleNotification::resumed, this, &Power::active);
    }
}

void Power::idled()
{
    m_idleNow = true;
    if (!m_screenOn || m_inhibited) {
        return;
    }
    qCInfo(lcPower, "idle, dimming");
    setDimmed(true);
    m_offTimer.start(dimMs(m_watchMs));
}

void Power::active()
{
    m_idleNow = false;
    m_offTimer.stop();
    // A touch during the fade that a timeout started keeps the screen on;
    // a power press has made up its mind.
    if (m_fadeTimer.isActive() && !m_lockAfterFade && !m_lockAfterKey.isActive() && m_fadeByTimeout) {
        cancelFade();
    }
    if (m_notificationWake) {
        m_notificationWake = false;
        rearmIdle();
    }
    setDimmed(false);
}

void Power::setDimmed(bool on)
{
    if (on == m_dimmed) {
        return;
    }
    m_dimmed = on;
    m_system->setDimmed(on);
    emit dimmedChanged();
}

void Power::inhibitorsChanged()
{
    get(QDBusConnection::sessionBus(), SESSION_MANAGER, SESSION_PATH, SESSION_MANAGER, "InhibitedActions", this,
        [this](const QVariant &flags) {
            const bool suspendBlocked = flags.toUInt() & InhibitSuspend;
            if (suspendBlocked != m_suspendInhibited) {
                m_suspendInhibited = suspendBlocked;
                considerSuspend();
            }
            const bool inhibited = flags.toUInt() & InhibitIdle;
            if (inhibited == m_inhibited) {
                return;
            }
            m_inhibited = inhibited;
            qCInfo(lcPower, "idle %s", inhibited ? "inhibited" : "allowed");
            emit inhibitedChanged();
            if (inhibited) {
                active();
            } else if (m_idleNow && m_screenOn) {
                // Idle all along: dim now and go off after the dim time.
                idled();
            }
        });
    readInhibitingApps();
}

// Which apps hold the screen on or the phone awake, from gnome-session's
// inhibitor objects, so wildos-perfd keeps them running in the background
// (navigation goes on while another app is in front).
void Power::readInhibitingApps()
{
    auto bus = QDBusConnection::sessionBus();
    call(bus, SESSION_MANAGER, SESSION_PATH, SESSION_MANAGER, "GetInhibitors", {}, this,
         [this, bus](const QDBusMessage &reply) {
             QList<QDBusObjectPath> paths;
             if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
                 reply.arguments().first().value<QDBusArgument>() >> paths;
             }
             const int serial = ++m_inhibitorRead;
             auto found = std::make_shared<QStringList>();
             auto left = std::make_shared<int>(paths.size());
             auto finish = [this, serial, found] {
                 if (serial != m_inhibitorRead) {
                     return;
                 }
                 found->removeDuplicates();
                 found->sort();
                 if (*found != m_inhibitingApps) {
                     m_inhibitingApps = *found;
                     qCInfo(lcPower, "apps keeping the screen on or the phone awake: %s",
                            qPrintable(m_inhibitingApps.join(QLatin1Char(' '))));
                     emit inhibitingAppsChanged();
                 }
             };
             if (paths.isEmpty()) {
                 finish();
                 return;
             }
             for (const QDBusObjectPath &p : std::as_const(paths)) {
                 call(bus, SESSION_MANAGER, p.path(), "org.gnome.SessionManager.Inhibitor", "GetFlags", {}, this,
                      [this, bus, p, found, left, finish](const QDBusMessage &flags) {
                          const uint f = flags.type() == QDBusMessage::ReplyMessage && !flags.arguments().isEmpty()
                              ? flags.arguments().first().toUInt() : 0;
                          if (!(f & (InhibitIdle | InhibitSuspend))) {
                              if (--*left == 0) finish();
                              return;
                          }
                          call(bus, SESSION_MANAGER, p.path(), "org.gnome.SessionManager.Inhibitor", "GetAppId", {},
                               this, [found, left, finish](const QDBusMessage &app) {
                                   if (app.type() == QDBusMessage::ReplyMessage && !app.arguments().isEmpty()) {
                                       QString id = app.arguments().first().toString();
                                       id.remove(QStringLiteral(".desktop"));
                                       if (!id.isEmpty() && id != QLatin1String("unknown")) {
                                           found->append(id);
                                       }
                                   }
                                   if (--*left == 0) finish();
                               });
                      });
             }
         });
}

void Power::goOff()
{
    qCInfo(lcPower, "screen timeout");
    m_notificationWake = false;
    fadeOff(false);
    m_fadeByTimeout = true;
}

void Power::fadeOff(bool lockNow)
{
    if (!m_screenOn) {
        if (lockNow) {
            m_screensaver->setLocked(true);
        }
        return;
    }
    m_lockAfterFade = m_lockAfterFade || lockNow;
    m_fadeByTimeout = false;
    if (m_fadeTimer.isActive()) {
        return;
    }
    qCInfo(lcPower, "fading out");
    m_fading = true;
    emit fadingChanged();
    m_fadeTimer.start();
}

void Power::cancelFade()
{
    m_fadeTimer.stop();
    m_lockAfterFade = false;
    if (m_fading) {
        qCInfo(lcPower, "fade cancelled");
        m_fading = false;
        emit fadingChanged();
    }
}

// The black is drawn: the screen goes off, locked now or after the grace
// period. The key's own lock (m_lockAfterKey) waits for a second press.
void Power::finishOff()
{
    const bool keyLock = m_lockAfterKey.isActive();
    bool lock = m_lockAfterFade;
    m_lockAfterFade = false;
    if (!lock && !keyLock && !m_screensaver->locked()) {
        if (lockAfterMs() == 0 || pinRequiredRegardless()) {
            lock = true;
        } else {
            m_graceUntil = bootMs() + lockAfterMs();
            m_graceTimer.start(lockAfterMs());
            qCInfo(lcPower, "grace period %d s", lockAfterMs() / 1000);
        }
    }
    if (lock) {
        // Locked first, so the lock screen is what the next frame shows
        // when the screen comes back.
        m_screensaver->setLocked(true);
    }
    setScreen(false);
}

void Power::checkGrace()
{
    if (m_graceUntil == 0) {
        return;
    }
    if (bootMs() < m_graceUntil) {
        if (!m_graceTimer.isActive()) {
            m_graceTimer.start(int(m_graceUntil - bootMs()));
        }
        return;
    }
    m_graceUntil = 0;
    m_graceTimer.stop();
    if (!m_screenOn) {
        qCInfo(lcPower, "grace period over, locking");
        m_screensaver->setLocked(true);
    }
}

void Power::togglePower()
{
    if (m_screenOn) {
        // The power key press that just woke an emulator's screen as input
        // is the same press: it must not turn it straight off again.
        if (m_wokeByInput.isValid() && m_wokeByInput.elapsed() < WakeArmMs) {
            return;
        }
        fadeOff(true);
    } else {
        turnScreenOn();
    }
}

void Power::turnScreenOff()
{
    fadeOff(true);
}

void Power::turnScreenOn()
{
    if (m_screenOn) {
        if (m_fadeTimer.isActive()) {
            cancelFade();
        }
        return;
    }
    // Back on before the key's lock fell due: lock now, as the screen
    // went off. Only the camera's double press stops that lock first.
    if (m_lockAfterKey.isActive()) {
        m_lockAfterKey.stop();
        m_screensaver->setLocked(true);
    }
    // Within the grace period the phone wakes as it was left.
    checkGrace();
    if (m_graceUntil != 0) {
        qCInfo(lcPower, "woken within the grace period");
    }
    m_graceUntil = 0;
    m_graceTimer.stop();
    setScreen(true);
}

void Power::notificationArrived()
{
    if (m_screenOn || m_suspending || !m_settings.value("power/wakeForNotifications", true).toBool()) {
        return;
    }
    qCInfo(lcPower, "notification, waking for 8 s");
    m_notificationWake = true;
    turnScreenOn();
}

void Power::screenOffByKey()
{
    if (!m_screenOn) {
        return;
    }
    if (m_screensaver->locked()) {
        fadeOff(true);
        return;
    }
    if (m_settings.value("power/powerKeyLocks", true).toBool()) {
        m_lockAfterKey.start();
    }
    fadeOff(false);
}

bool Power::ringingCall() const
{
    return m_calls->ringing();
}

// wild-phone plays the ring and owns the call, so it does both.
void Power::setRotation(Rotation *rotation)
{
    m_rotation = rotation;
    connect(rotation, &Rotation::changed, this, &Power::orientationChanged);
    connect(this, &Power::screenOnChanged, this, &Power::updateMotionWatch);
    if (m_calls) {
        connect(m_calls, &Calls::changed, this, &Power::updateMotionWatch);
    }
    // A change in Settings is picked up the next time the screen goes off.
    updateMotionWatch();
}

void Power::updateMotionWatch()
{
    if (!m_rotation) {
        return;
    }
    const bool lift = m_settings.value("gestures/liftToWake", false).toBool()
        || m_settings.value("gestures/liftToCheck", false).toBool();
    const bool flip = m_settings.value("gestures/flipToSilence", false).toBool();
    m_rotation->setMotionWatch((!m_screenOn && lift) || (flip && ringingCall()));
}

// Flat (no orientation) to upright: picked up. Upright to flat while
// ringing, with something over the screen: laid face down.
void Power::orientationChanged()
{
    const QString o = m_rotation->orientation();
    const QString was = m_lastOrientation;
    m_lastOrientation = o;
    if (o == was) {
        return;
    }
    if (!m_screenOn && was.isEmpty() && o == u"normal"
        && (m_settings.value("gestures/liftToWake", false).toBool()
            || m_settings.value("gestures/liftToCheck", false).toBool())) {
        qCInfo(lcPower, "picked up: screen on");
        turnScreenOn();
        return;
    }
    if (o.isEmpty() && ringingCall() && m_settings.value("gestures/flipToSilence", false).toBool()) {
        m_proximity->check([this](bool near) {
            if (near && ringingCall()) {
                qCInfo(lcPower, "turned face down: silencing");
                silenceOrDecline(false);
            }
        });
    }
}

void Power::silenceOrDecline(bool decline)
{
    qCInfo(lcPower, "%s the ringing call", decline ? "declining" : "silencing");
    call(QDBusConnection::sessionBus(), "org.wildos.Phone", "/org/wildos/Phone", "org.wildos.Phone",
         decline ? "Decline" : "SilenceRinging", {});
}

void Power::powerPressed()
{
    m_powerHeld = true;
    if (m_powerMenuShown && m_screenOn) {
        qCInfo(lcPower, "power key: closing the power menu");
        m_powerUsed = true;
        m_lastPress.invalidate();
        emit powerMenuCloseRequested();
        return;
    }
    // The press that woke the phone has already turned the screen on; some
    // power keys also report it once the phone is up. The same for the
    // press that woke an emulator's screen as input.
    if ((m_screenOn && m_wokeByKey.isValid() && m_wokeByKey.elapsed() < 1500)
        || (m_screenOn && m_wokeByInput.isValid() && m_wokeByInput.elapsed() < WakeArmMs)) {
        m_wokeByKey.invalidate();
        m_wokeByInput.invalidate();
        m_powerUsed = true;
        m_lastPress.start();
        return;
    }
    if (m_volumeDownHeld) {
        qCInfo(lcPower, "power and volume down: screenshot");
        m_volumeDownDelay.stop();
        m_powerUsed = true;
        m_lastPress.invalidate();
        m_volumeHeld = 0;
        m_volumeRepeat.stop();
        emit screenshotRequested();
        return;
    }
    // Settings > Safety > Emergency SOS: five quick presses start it,
    // whatever else the presses did on the way.
    if (m_sosWindow.isValid() && m_sosWindow.elapsed() < SosWindowMs) {
        ++m_sosPresses;
    } else {
        m_sosPresses = 1;
        m_sosWindow.start();
    }
    if (m_sosPresses >= 5 && m_settings.value("sos/on", false).toBool()) {
        qCInfo(lcPower, "power key pressed five times: emergency SOS");
        m_sosPresses = 0;
        m_sosWindow.invalidate();
        m_powerUsed = true;
        m_lastPress.invalidate();
        m_holdTimer.stop();
        setScreen(true);
        if (!AppScope::launch(QStringLiteral("org.wildos.Phone"), QStringLiteral("wild-phone"),
                              {QStringLiteral("--emergency"), QStringLiteral("--sos")})) {
            qCWarning(lcPower, "could not start emergency SOS");
        }
        return;
    }
    // Settings > System > Gestures > Double press power for camera.
    const bool second = m_settings.value("power/doublePressCamera", true).toBool()
        && m_lastPress.isValid() && m_lastPress.elapsed() < DoublePressMs;
    m_lastPress.start();
    if (second) {
        qCInfo(lcPower, "power key pressed twice: camera");
        m_powerUsed = true;
        m_lastPress.invalidate();
        m_holdTimer.stop();
        m_lockAfterKey.stop();
        m_graceUntil = 0;
        m_graceTimer.stop();
        setScreen(true);
        // The camera's Quick capture takes a photo when it comes to the
        // front within moments of this, whether it starts or was open.
        const QString runtime = QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation) + "/wildos";
        QDir().mkpath(runtime);
        QSaveFile mark(runtime + "/camera-power-press");
        if (mark.open(QIODevice::WriteOnly)) {
            mark.write(QByteArray::number(QDateTime::currentMSecsSinceEpoch()));
            mark.commit();
        }
        emit cameraRequested();
        return;
    }
    qCInfo(lcPower, "power key");
    m_powerUsed = !m_screenOn;
    turnScreenOn();
    m_holdTimer.start();
}

void Power::powerReleased()
{
    m_powerHeld = false;
    m_holdTimer.stop();
    if (m_powerUsed) {
        m_powerUsed = false;
        return;
    }
    // An incoming call: the first press silences it, the second declines.
    if (ringingCall()) {
        silenceOrDecline(m_ringSilenced);
        m_ringSilenced = true;
        m_lastPress.invalidate();
        return;
    }
    // Settings > Accessibility > Power button ends call.
    if (m_calls && m_calls->active() && m_settings.value("power/endsCall", false).toBool()) {
        qCInfo(lcPower, "power key: ending the call");
        m_calls->hangUp();
        m_lastPress.invalidate();
        return;
    }
    screenOffByKey();
}

bool Power::keyFilter(const QString &name, bool pressed)
{
    int direction;
    if (name == QLatin1String("XF86AudioRaiseVolume")) {
        direction = 1;
    } else if (name == QLatin1String("XF86AudioLowerVolume")) {
        direction = -1;
    } else if (name == QLatin1String("XF86AudioMute")) {
        direction = 0;
    } else {
        return false;
    }
    if (!pressed) {
        if (direction == -1) {
            m_volumeDownHeld = false;
        }
        if (direction == m_volumeHeld) {
            m_volumeHeld = 0;
            m_volumeRepeat.stop();
        }
        return true;
    }
    if (direction == -1) {
        m_volumeDownHeld = true;
    }
    if (!m_screenOn) {
        m_volumeWhileOff.start();
        m_wakeByInput.stop();
        if (direction != 0 && m_media->playing() && !m_calls->active()) {
            volumeStep(direction, false);
            m_volumeHeld = direction;
            m_volumeRepeat.start(RepeatDelayMs);
        } else {
            qCInfo(lcPower, "volume key with the screen off and nothing playing: ignored");
        }
        return true;
    }
    if (ringingCall()) {
        if (!m_ringSilenced) {
            silenceOrDecline(false);
            m_ringSilenced = true;
        }
        return true;
    }
    if (m_powerMenuShown) {
        return true;
    }
    if (direction == -1 && m_powerHeld) {
        if (!m_holdTimer.isActive() && m_powerUsed) {
            // The press woke the screen: the key is plain volume.
            volumeStep(-1, false);
            m_volumeHeld = -1;
            m_volumeRepeat.start(RepeatDelayMs);
            return true;
        }
        qCInfo(lcPower, "power and volume down: screenshot");
        m_holdTimer.stop();
        m_powerUsed = true;
        m_lastPress.invalidate();
        emit screenshotRequested();
        return true;
    }
    if (direction == -1) {
        m_volumeDownDelay.start();
    } else {
        volumeStep(direction, false);
    }
    if (direction != 0) {
        m_volumeHeld = direction;
        m_volumeRepeat.start(RepeatDelayMs);
    }
    return true;
}

void Power::volumeStep(int direction, bool repeat)
{
    if (!m_screenOn) {
        // Straight to the media volume: nothing is drawn with the screen off.
        if (m_media->playing()) {
            m_system->volumeKey(direction);
            qCInfo(lcPower, "volume key with the screen off: media volume stepped %+d", direction);
        }
        return;
    }
    emit volumeKey(direction, repeat);
}

void Power::cameraVolumeKey(const QString &appId, int direction)
{
    call(QDBusConnection::sessionBus(), appId, "/org/wildos/Camera", "org.wildos.Camera", "VolumeKey", {}, this,
         [this, direction](const QDBusMessage &reply) {
             const bool took = reply.type() == QDBusMessage::ReplyMessage && reply.arguments().value(0).toBool();
             qCInfo(lcPower, "volume key %s by the camera", took ? "taken" : "not taken");
             if (!took) {
                 emit cameraDeclinedVolume(direction);
             }
         });
}

void Power::setScreen(bool on)
{
    // Back from a fade that had not gone dark yet (the camera's double
    // press) is the screen coming on again as far as anyone can see.
    const bool changed = on != m_screenOn || (on && m_fading);
    m_screenOn = on;
    m_offTimer.stop();
    m_fadeTimer.stop();
    m_idleNow = false;
    if (on && m_fading) {
        m_fading = false;
        emit fadingChanged();
    }
    if (!on) {
        m_notificationWake = false;
        m_volumeHeld = 0;
        m_volumeRepeat.stop();
    }
    // Off with the always-on display: the panel stays lit for its face,
    // except in a pocket or face down.
    const bool aod = !on && m_settings.value("display/alwaysOn", false).toBool()
        && !(m_proximity->available() && m_proximity->near());
    if (!m_output->setOn(on || aod) && !on) {
        qCWarning(lcPower, "the compositor cannot turn the screen off; it stays on, locked");
    }
    setDimmed(false);
    if (aod != m_aod) {
        m_aod = aod;
        m_system->setAodBacklight(aod);
        emit aodChanged();
    }
    m_media->setScreenOn(on);
    call(QDBusConnection::systemBus(), LOGIN1, "/org/freedesktop/login1/session/auto",
         "org.freedesktop.login1.Session", "SetIdleHint", {!on});
    rearmIdle();
    if (changed) {
        qCInfo(lcPower, "screen %s", on ? "on" : "off");
        emit screenOnChanged();
    }
    if (on) {
        m_suspendTimer.stop();
    } else {
        considerSuspend();
    }
}

// Why the phone must stay awake with its screen off, or empty if it may
// sleep. Each reason is one Android also honours with a wake lock.
QString Power::suspendBlocker() const
{
    if (!m_settings.value("power/suspend", true).toBool()) {
        return QStringLiteral("suspend turned off");
    }
    if (m_suspendInhibited) {
        return QStringLiteral("an app keeps the phone awake");
    }
    if (m_calls->active()) {
        return QStringLiteral("call");
    }
    // The display driver turns the panel off in sleep, face and all.
    if (m_aod) {
        return QStringLiteral("always-on display");
    }
    if (m_media->playing()) {
        return QStringLiteral("playing");
    }
    // Night maintenance (updates, fstrim) runs only on mains power and needs
    // the phone awake for it; on a charger that keeps up staying awake costs
    // nothing. Plugged in but still discharging sleeps as on battery.
    if (m_system->chargerKeepsUp() && !m_settings.value("power/suspendOnCharger", false).toBool()) {
        return QStringLiteral("external power");
    }
    return {};
}

void Power::considerSuspend()
{
    if (m_screenOn || m_suspending) {
        m_suspendTimer.stop();
        return;
    }
    const QString blocker = suspendBlocker();
    if (!blocker.isEmpty()) {
        if (m_suspendTimer.isActive()) {
            qCInfo(lcPower, "staying awake: %s", qPrintable(blocker));
        }
        m_suspendTimer.stop();
        return;
    }
    if (!m_suspendTimer.isActive()) {
        m_suspendTimer.start();
    }
}

void Power::suspend()
{
    if (m_screenOn || !suspendBlocker().isEmpty()) {
        return;
    }
    qCInfo(lcPower, "suspending");
    m_suspending = true;
    m_wakeupsBefore = powerKeyWakeups();
    call(QDBusConnection::systemBus(), LOGIN1, LOGIN1_PATH, LOGIN1_MANAGER, "Suspend", {false}, this,
         [this](const QDBusMessage &reply) {
             if (reply.type() == QDBusMessage::ErrorMessage) {
                 // A block inhibitor, or no suspend on this machine. Try
                 // again later rather than in a loop.
                 qCWarning(lcPower, "could not suspend: %s", qPrintable(reply.errorMessage()));
                 m_suspending = false;
                 QTimer::singleShot(60000, this, &Power::considerSuspend);
             }
         });
}

void Power::prepareForSleep(bool start)
{
    if (start) {
        m_suspending = true;
        // Something else (logind, a lid) may have started this. A grace
        // period still running is checked again on the way back.
        if (m_graceUntil == 0) {
            m_screensaver->setLocked(true);
        }
        return;
    }
    m_suspending = false;
    checkGrace();
    // Android's wakeup reasons: the power key lights the screen, anything
    // else (the modem, an alarm) only gets the phone up for a moment.
    const bool byKey = m_wakeupsBefore >= 0 && powerKeyWakeups() > m_wakeupsBefore;
    m_wakeupsBefore = -1;
    const bool byTap = !byKey && touchWokeUs();
    qCInfo(lcPower, "resumed%s", byKey ? " by the power key" : byTap ? " by the touchscreen" : "");
    emit resumed();
    if (byKey && !m_screenOn) {
        m_wokeByKey.start();
        turnScreenOn();
    } else if (byTap) {
        // The tap itself is lost: on resume the controller reports that
        // it has reset rather than the touch, so no wake key comes from
        // the driver (2026-11-27, tap to wake dead once the phone slept).
        tapToWake();
    }
    // Whatever woke the phone gets a moment, then it sleeps again; the
    // power key, a call or an app turns the screen on in that time.
    considerSuspend();
}

// Times a power key has woken the phone, from the kernel's wakeup sources:
// the ACPI power button, a PMIC's power key, GPIO keys. A key that wakes
// the phone is not always reported as a key press as well (ACPI swallows
// it), so this is how the shell knows.
int Power::powerKeyWakeups()
{
    static const QRegularExpression keys(QStringLiteral("PWRBN|pwrkey|power.?button|gpio.keys"),
                                         QRegularExpression::CaseInsensitiveOption);
    int total = 0;
    QDir dir(QStringLiteral("/sys/class/wakeup"));
    for (const QString &source : dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot)) {
        QFile name(dir.filePath(source + "/name"));
        if (!name.open(QIODevice::ReadOnly) || !keys.match(QString::fromUtf8(name.readAll())).hasMatch()) {
            continue;
        }
        QFile count(dir.filePath(source + "/event_count"));
        if (count.open(QIODevice::ReadOnly)) {
            total += count.readAll().trimmed().toInt();
        }
    }
    return total;
}

void Power::powerOff()
{
    qCInfo(lcPower, "powering off");
    call(QDBusConnection::systemBus(), LOGIN1, LOGIN1_PATH, LOGIN1_MANAGER, "PowerOff", {true});
}

void Power::restart()
{
    qCInfo(lcPower, "restarting");
    call(QDBusConnection::systemBus(), LOGIN1, LOGIN1_PATH, LOGIN1_MANAGER, "Reboot", {true});
}

void Power::restartSafeMode()
{
    const QString config = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) + "/wildos";
    QDir().mkpath(config);
    QFile token(config + "/safe-mode-next");
    if (token.open(QIODevice::WriteOnly)) {
        token.close();
    }
    qCInfo(lcPower, "restarting into safe mode");
    restart();
}

void Power::openCamera(bool secure)
{
    // A camera already open behind the lock screen would show its gallery,
    // so the locked phone always gets a copy of its own.
    if (!AppScope::launch(QStringLiteral("org.wildos.Camera"), QStringLiteral("wild-camera"),
                          secure ? QStringList{QStringLiteral("--secure")} : QStringList{})) {
        qCWarning(lcPower, "could not start the camera");
    }
}

void Power::openEmergency()
{
    if (!AppScope::launch(QStringLiteral("org.wildos.Phone"), QStringLiteral("wild-phone"),
                          {QStringLiteral("--emergency")})) {
        qCWarning(lcPower, "could not start the emergency dialer");
    }
}

void Power::setWindowControl(WindowControl *windowControl)
{
    m_windowControl = windowControl;
    connect(windowControl, &WindowControl::wakeDoubleTap, this, [this] {
        if (m_screenOn || !m_settings.value("power/doubleTapWake", true).toBool()) {
            return;
        }
        qCInfo(lcPower, "double tap, waking");
        turnScreenOn();
    });
    connect(windowControl, &WindowControl::availableChanged, this, &Power::publishCapabilities);
    publishCapabilities();
}

// What Settings needs to know about this phone to show or hide a setting:
// key=value lines in $XDG_RUNTIME_DIR/wildos/shell-capabilities. Tap to wake
// needs a compositor that reads touch with the panel off.
void Power::publishCapabilities()
{
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation) + "/wildos";
    QDir().mkpath(dir);
    QSaveFile f(dir + "/shell-capabilities");
    if (!f.open(QIODevice::WriteOnly)) {
        return;
    }
    const bool tapToWake = m_windowControl && m_windowControl->gesturesAvailable();
    f.write(QByteArray("doubleTapWake=") + (tapToWake ? "true" : "false") + "\n");
    // Settings > Notifications and Modes, applied by NotificationModel and,
    // for calls, by wild-phone and Calls::mayRing.
    f.write("notificationBlocking=true\nnotificationHistory=true\npriorityConversations=true\ndndExceptions=true\n");
    f.commit();
}

QString Power::defaultCameraApp() const
{
    static const QString fallback = QStringLiteral("org.wildos.Camera");
    static const QByteArray key = "x-scheme-handler/x-wildos-camera=";
    // mimeapps.list in the user's config first, then the system's, as the
    // freedesktop spec orders them.
    QStringList lists;
    for (const QString &dir : QStandardPaths::standardLocations(QStandardPaths::GenericConfigLocation)) {
        lists << dir + QStringLiteral("/mimeapps.list");
    }
    for (const QString &dir : QStandardPaths::standardLocations(QStandardPaths::ApplicationsLocation)) {
        lists << dir + QStringLiteral("/mimeapps.list");
    }
    for (const QString &path : std::as_const(lists)) {
        QFile f(path);
        if (!f.open(QIODevice::ReadOnly)) {
            continue;
        }
        bool defaults = false;
        while (!f.atEnd()) {
            const QByteArray line = f.readLine().trimmed();
            if (line.startsWith('[')) {
                defaults = line == "[Default Applications]";
            } else if (defaults && line.startsWith(key)) {
                for (const QByteArray &entry : line.mid(key.size()).split(';')) {
                    const QString id = QString::fromUtf8(entry.trimmed()).remove(QStringLiteral(".desktop"));
                    if (!id.isEmpty()
                        && !QStandardPaths::locate(QStandardPaths::ApplicationsLocation, id + ".desktop").isEmpty()) {
                        return id;
                    }
                }
            }
        }
    }
    return fallback;
}

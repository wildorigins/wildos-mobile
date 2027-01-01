#include "device.h"
#include "batteryhealth.h"

#include <QCollator>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusInterface>
#include <QDBusObjectPath>
#include <QDBusReply>
#include <QDBusVariant>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QLocale>
#include <QProcess>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QSysInfo>

#include <algorithm>
#include <unistd.h>

namespace {
const QString UPOWER = "org.freedesktop.UPower";
const QString DISPLAY_DEVICE = "/org/freedesktop/UPower/devices/DisplayDevice";
const QString PROPS = "org.freedesktop.DBus.Properties";
// power-profiles-daemon took UPower's name in 0.20 and keeps the old one
// for older clients; the new one is asked first.
const QString PPD = "org.freedesktop.UPower.PowerProfiles";
const QString PPD_PATH = "/org/freedesktop/UPower/PowerProfiles";
const QString PPD_OLD = "net.hadess.PowerProfiles";
const QString PPD_OLD_PATH = "/net/hadess/PowerProfiles";
const QString ACCOUNTS = "org.freedesktop.Accounts";
const QString LOCALE1 = "org.freedesktop.locale1";
const QString LOCALE1_PATH = "/org/freedesktop/locale1";
// The categories a regional format sets; LANG keeps the language.
const QStringList FORMAT_KEYS = {"LC_NUMERIC", "LC_TIME", "LC_MONETARY", "LC_PAPER", "LC_MEASUREMENT"};

QVariant sysProp(const QString &service, const QString &path, const QString &iface, const QString &name)
{
    QDBusInterface props(service, path, PROPS, QDBusConnection::systemBus());
    QDBusReply<QDBusVariant> r = props.call("Get", iface, name);
    return r.isValid() ? r.value().variant() : QVariant();
}

QString run(const QString &program, const QStringList &args)
{
    QProcess p;
    p.start(program, args);
    if (!p.waitForFinished(2000) || p.exitCode() != 0) {
        return {};
    }
    return QString::fromUtf8(p.readAllStandardOutput()).trimmed();
}

QString readFile(const QString &path)
{
    QFile f(path);
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()).trimmed() : QString();
}
} // namespace

Device::Device(QObject *parent)
    : QObject(parent)
{
    QDBusConnection::systemBus().connect(UPOWER, DISPLAY_DEVICE, PROPS, "PropertiesChanged", this,
                                         SLOT(refreshBattery()));
    QDBusConnection::systemBus().connect(UPOWER, "/org/freedesktop/UPower", PROPS, "PropertiesChanged", this,
                                         SLOT(refreshBattery()));
    QDBusConnection::systemBus().connect(PPD, PPD_PATH, PROPS, "PropertiesChanged", this,
                                         SLOT(refreshBattery()));
    QDBusConnection::systemBus().connect(PPD_OLD, PPD_OLD_PATH, PROPS, "PropertiesChanged", this,
                                         SLOT(refreshBattery()));
    refreshBattery();

    QDir dir("/sys/class/backlight");
    const auto entries = dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot);
    if (!entries.isEmpty()) {
        m_backlight = entries.first();
        m_backlightMax = readFile(dir.filePath(m_backlight + "/max_brightness")).toInt();
        if (m_backlightMax > 0) {
            m_brightness = readFile(dir.filePath(m_backlight + "/brightness")).toInt() * 100 / m_backlightMax;
        } else {
            m_backlight.clear();
        }
    }
    const QString idle = run("gsettings", {"get", "org.gnome.desktop.session", "idle-delay"});
    const auto m = QRegularExpression("(\\d+)\\s*$").match(idle);
    if (m.hasMatch()) {
        m_screenOff = m.captured(1).toInt();
    }

    readLocale();

    const QString osRelease = readFile("/etc/os-release");
    const auto pm = QRegularExpression("^PRETTY_NAME=\"?([^\"\\n]+)", QRegularExpression::MultilineOption).match(osRelease);
    m_osName = (pm.hasMatch() ? pm.captured(1) : QSysInfo::prettyProductName()).remove("GNU/Linux ");
    m_wildVersion = run("dpkg-query", {"-W", "-f=${Version}", "wildos-mobile-base"});
    m_model = readFile("/proc/device-tree/model").remove(QChar(0));
    if (m_model.isEmpty()) {
        const QString vendor = readFile("/sys/class/dmi/id/sys_vendor");
        const QString product = readFile("/sys/class/dmi/id/product_name");
        m_model = (vendor + " " + product).trimmed();
    }
    m_kernel = QSysInfo::kernelVersion();
    m_encrypted = run("lsblk", {"-nro", "TYPE"}).split('\n').contains("crypt");
}

void Device::refreshBattery()
{
    const uint type = sysProp(UPOWER, DISPLAY_DEVICE, UPOWER + ".Device", "Type").toUInt();
    m_hasBattery = type == 2 && sysProp(UPOWER, DISPLAY_DEVICE, UPOWER + ".Device", "IsPresent").toBool();
    m_onMains = !sysProp(UPOWER, "/org/freedesktop/UPower", UPOWER, "OnBattery").toBool();
    if (m_hasBattery) {
        m_percent = qRound(sysProp(UPOWER, DISPLAY_DEVICE, UPOWER + ".Device", "Percentage").toDouble());
        const uint state = sysProp(UPOWER, DISPLAY_DEVICE, UPOWER + ".Device", "State").toUInt();
        m_charging = state == 1 || state == 4 || state == 5;
        m_toEmpty = sysProp(UPOWER, DISPLAY_DEVICE, UPOWER + ".Device", "TimeToEmpty").toLongLong();
        m_toFull = sysProp(UPOWER, DISPLAY_DEVICE, UPOWER + ".Device", "TimeToFull").toLongLong();
        // The display device is a sum and has no capacity; the battery has.
        m_capacity = 0;
        QDBusInterface upower(UPOWER, "/org/freedesktop/UPower", UPOWER, QDBusConnection::systemBus());
        QDBusReply<QList<QDBusObjectPath>> list = upower.call("EnumerateDevices");
        if (list.isValid()) {
            for (const QDBusObjectPath &d : list.value()) {
                if (sysProp(UPOWER, d.path(), UPOWER + ".Device", "Type").toUInt() == 2
                    && sysProp(UPOWER, d.path(), UPOWER + ".Device", "PowerSupply").toBool()) {
                    const QString native = sysProp(UPOWER, d.path(), UPOWER + ".Device", "NativePath").toString();
                    m_capacity = batteryhealth::percentOfDesign(batteryhealth::supplyDir(native.toStdString()));
                    if (m_capacity <= 0) {
                        m_capacity = sysProp(UPOWER, d.path(), UPOWER + ".Device", "Capacity").toDouble();
                    }
                    break;
                }
            }
        }
    }
    auto *bus = QDBusConnection::systemBus().interface();
    const auto present = [bus](const QString &name) {
        return bus && (bus->isServiceRegistered(name).value() || bus->activatableServiceNames().value().contains(name));
    };
    m_ppd.clear();
    if (present(PPD)) {
        m_ppd = PPD;
        m_ppdPath = PPD_PATH;
    } else if (present(PPD_OLD)) {
        m_ppd = PPD_OLD;
        m_ppdPath = PPD_OLD_PATH;
    }
    m_hasPowerSaver = !m_ppd.isEmpty();
    m_powerSaver = m_hasPowerSaver
        && sysProp(m_ppd, m_ppdPath, m_ppd, "ActiveProfile").toString() == "power-saver";
    emit batteryChanged();
}

QString Device::batterySummary() const
{
    if (!m_hasBattery) {
        return tr("No battery, on mains power");
    }
    if (m_charging) {
        if (m_percent >= 100) {
            return tr("%1%, fully charged").arg(m_percent);
        }
        if (m_toFull > 0) {
            const QDateTime full = QDateTime::currentDateTime().addSecs(m_toFull);
            return tr("%1%, full by %2").arg(m_percent).arg(full.toString("HH:mm"));
        }
        return tr("%1%, charging").arg(m_percent);
    }
    if (m_toEmpty > 0) {
        const QDateTime end = QDateTime::currentDateTime().addSecs(m_toEmpty);
        const qint64 days = QDate::currentDate().daysTo(end.date());
        if (days == 0) {
            return tr("%1%, lasts until %2").arg(m_percent).arg(end.toString("HH:mm"));
        }
        if (days == 1) {
            return tr("%1%, lasts until tomorrow").arg(m_percent);
        }
        return tr("%1%, lasts until %2").arg(m_percent).arg(QLocale().dayName(end.date().dayOfWeek()));
    }
    return tr("%1%").arg(m_percent);
}

QString Device::batteryDetail() const
{
    if (!m_hasBattery) {
        return tr("This phone has no battery that Wild OS can read. In the emulator that is expected: it runs on the computer's power.");
    }
    if (m_charging) {
        return m_percent >= 100 ? tr("Charged and still plugged in.") : tr("Charging now.");
    }
    if (m_toEmpty > 0) {
        const qlonglong h = m_toEmpty / 3600, mins = (m_toEmpty % 3600) / 60;
        return h > 0 ? tr("About %1 h %2 min left at the way you use it now.").arg(h).arg(mins)
                     : tr("About %1 min left.").arg(mins);
    }
    return tr("Working out how long the battery will last.");
}

QString Device::batteryUntil() const
{
    if (!m_hasBattery) {
        return tr("No battery");
    }
    if (m_charging) {
        if (m_percent >= 100) {
            return tr("Fully charged");
        }
        if (m_toFull > 0) {
            return tr("Full by %1").arg(QDateTime::currentDateTime().addSecs(m_toFull).toString("HH:mm"));
        }
        return tr("Charging");
    }
    if (m_toEmpty > 0) {
        const QDateTime end = QDateTime::currentDateTime().addSecs(m_toEmpty);
        const qint64 days = QDate::currentDate().daysTo(end.date());
        if (days == 0) {
            return tr("Until %1").arg(end.toString("HH:mm"));
        }
        if (days == 1) {
            return tr("Until tomorrow %1").arg(end.toString("HH:mm"));
        }
        return tr("Until %1 %2").arg(QLocale().dayName(end.date().dayOfWeek()), end.toString("HH:mm"));
    }
    return tr("Working out how long it lasts");
}

QString Device::batteryHealth() const
{
    // Below 80% of its design capacity is where phone makers call a
    // battery worn.
    if (!m_hasBattery || m_capacity <= 0) {
        return {};
    }
    const int c = qRound(qMin(100.0, m_capacity));
    return c >= 80 ? tr("Normal, %1% of new").arg(c) : tr("Worn, %1% of new").arg(c);
}

void Device::setPowerSaver(bool on)
{
    if (m_ppd.isEmpty()) {
        return;
    }
    QDBusInterface props(m_ppd, m_ppdPath, PROPS, QDBusConnection::systemBus());
    props.call("Set", m_ppd, "ActiveProfile", QVariant::fromValue(QDBusVariant(on ? "power-saver" : "balanced")));
    // Read back rather than assume: the daemon refuses a profile it cannot
    // set, and the switch must not say on for that.
    refreshBattery();
}

void Device::setBrightness(int percent)
{
    if (m_backlight.isEmpty()) {
        return;
    }
    m_brightness = qBound(1, percent, 100);
    // logind lets the active session set the backlight without privileges.
    QDBusInterface session("org.freedesktop.login1", "/org/freedesktop/login1/session/auto",
                           "org.freedesktop.login1.Session", QDBusConnection::systemBus());
    session.asyncCall("SetBrightness", QString("backlight"), m_backlight, uint(m_brightness * m_backlightMax / 100));
    emit displayChanged();
}

void Device::setScreenOffSeconds(int seconds)
{
    m_screenOff = qMax(0, seconds);
    QProcess::startDetached("gsettings", {"set", "org.gnome.desktop.session", "idle-delay",
                                          QString("uint32 %1").arg(m_screenOff)});
    emit displayChanged();
}

QString Device::userPath() const
{
    QDBusInterface accounts(ACCOUNTS, "/org/freedesktop/Accounts", ACCOUNTS, QDBusConnection::systemBus());
    QDBusReply<QDBusObjectPath> r = accounts.call("FindUserById", qlonglong(getuid()));
    return r.isValid() ? r.value().path() : QString();
}

QString Device::nameFor(const QString &locale)
{
    const QLocale l(locale.section('.', 0, 0));
    if (l.language() == QLocale::C) {
        return QStringLiteral("English");
    }
    const QString lang = l.nativeLanguageName();
    const QString land = l.nativeTerritoryName();
    if (l.language() == QLocale::English) {
        const QString code = locale.section('.', 0, 0).section('_', 1);
        if (code == "GB") return QStringLiteral("English (UK)");
        if (code == "US") return QStringLiteral("English (US)");
    }
    QString name = lang.isEmpty() ? locale : lang.left(1).toUpper() + lang.mid(1);
    if (!land.isEmpty()) {
        name += " (" + land + ")";
    }
    return name;
}


QStringList Device::generatedLocales()
{
    // Only locales the system has generated work; localectl and locale -a
    // both list the generated set. Asked once: QML reads a list property
    // again for every element it touches, and each read would wait on
    // localectl.
    static QStringList cached;
    static bool asked = false;
    if (asked) {
        return cached;
    }
    asked = true;
    QStringList locales;
    QString out = run("localectl", {"list-locales", "--no-pager"});
    if (out.isEmpty()) {
        out = run("locale", {"-a"});
    }
    for (const QString &l : out.split('\n', Qt::SkipEmptyParts)) {
        if (l.contains(".utf8") || l.contains(".UTF-8")) {
            const QString base = l.section('.', 0, 0);
            if (base.contains('_') && !locales.contains(base + ".UTF-8")) {
                locales << base + ".UTF-8";
            }
        }
    }
    cached = locales;
    return locales;
}

QVariantList Device::sortedNames(QStringList locales, const QString &current)
{
    const QString cur = current.contains('.') ? current : current + ".UTF-8";
    if (!current.isEmpty() && !locales.contains(cur)) {
        locales << cur;
    }
    QVariantList out;
    for (const QString &l : locales) {
        out.append(QVariantMap{{"id", l}, {"name", nameFor(l)}, {"sample", sampleFor(l)}});
    }
    QCollator c;
    std::sort(out.begin(), out.end(), [&](const QVariant &a, const QVariant &b) {
        return c.compare(a.toMap().value("name").toString(), b.toMap().value("name").toString()) < 0;
    });
    return out;
}

QVariantList Device::languages() const
{
    // Kept until the language changes: QML reads the whole list again for
    // each element it touches.
    if (m_languagesFor != m_language || m_languages.isEmpty()) {
        m_languages = sortedNames(generatedLocales(), m_language);
        m_languagesFor = m_language;
    }
    return m_languages;
}

QVariantList Device::formatLocales() const
{
    return sortedNames(generatedLocales(), m_formats);
}

QString Device::sampleFor(const QString &locale)
{
    const QLocale l(locale.section('.', 0, 0));
    const QDateTime when(QDate(2026, 3, 9), QTime(14, 30));
    return l.toString(when.date(), QLocale::ShortFormat) + ", " + l.toString(when.time(), QLocale::ShortFormat)
        + ", " + l.toString(1234.5, 'f', 1);
}

QString Device::userLocaleFile()
{
    return QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation)
        + "/environment.d/50-wildos-locale.conf";
}

void Device::readLocale()
{
    // localed holds the phone's own setting; the user's file wins at login,
    // so it is read over it.
    QHash<QString, QString> vars;
    for (const QString &kv : sysProp(LOCALE1, LOCALE1_PATH, LOCALE1, "Locale").toStringList()) {
        vars.insert(kv.section('=', 0, 0), kv.section('=', 1));
    }
    QFile user(userLocaleFile());
    if (user.open(QIODevice::ReadOnly | QIODevice::Text)) {
        for (const QString &line : QString::fromUtf8(user.readAll()).split('\n')) {
            if (line.contains('=') && !line.startsWith('#')) {
                vars.insert(line.section('=', 0, 0).trimmed(), line.section('=', 1).trimmed());
            }
        }
    }
    m_language = vars.value("LANG");
    if (m_language.isEmpty()) {
        m_language = sysProp(ACCOUNTS, userPath(), "org.freedesktop.Accounts.User", "Language").toString();
    }
    if (m_language.isEmpty()) {
        m_language = QLocale().name() + ".UTF-8";
    }
    m_formats = vars.value("LC_TIME", m_language);
}

void Device::applyLocale()
{
    QStringList env{"LANG=" + m_language};
    if (m_formats.section('.', 0, 0) != m_language.section('.', 0, 0)) {
        for (const QString &k : FORMAT_KEYS) {
            env << k + "=" + m_formats;
        }
    }
    m_localeError.clear();

    // The session takes its language from this file at login (systemd's
    // environment.d), so the choice holds even where localed refuses.
    const QString path = userLocaleFile();
    QDir().mkpath(QFileInfo(path).absolutePath());
    QFile f(path);
    if (f.open(QIODevice::WriteOnly | QIODevice::Truncate | QIODevice::Text)) {
        f.write("# Written by Wild OS Settings: Language and Regional formats.\n");
        f.write(env.join('\n').toUtf8() + "\n");
    } else {
        m_localeError = tr("Could not save the language for your account.");
    }

    // The phone's own language: the start-up screens and anything outside
    // the session. Debian refuses localed's SetLocale, so the helper writes
    // /etc/default/locale.
    auto *helper = new QProcess(this);
    connect(helper, &QProcess::finished, this, [this, helper](int code, QProcess::ExitStatus status) {
        if (status != QProcess::NormalExit || code != 0) {
            const QString why = QString::fromUtf8(helper->readAllStandardError()).trimmed().section(QLatin1Char('\n'), -1);
            m_localeError = tr("The phone's own language was not changed: %1").arg(why.isEmpty() ? tr("the helper failed") : why);
            emit languageChanged();
        }
        helper->deleteLater();
    });
    helper->start("pkexec", {"/usr/libexec/wild-settings/wild-settings-helper", "locale", m_language, m_formats});

    // GNOME's apps ask AccountsService.
    QDBusMessage lang = QDBusMessage::createMethodCall(ACCOUNTS, userPath(), "org.freedesktop.Accounts.User", "SetLanguage");
    lang.setArguments({m_language});
    QDBusConnection::systemBus().asyncCall(lang);
    QDBusMessage fmt = QDBusMessage::createMethodCall(ACCOUNTS, userPath(), "org.freedesktop.Accounts.User", "SetFormatsLocale");
    fmt.setArguments({m_formats});
    QDBusConnection::systemBus().asyncCall(fmt);
    emit languageChanged();
}

void Device::setLanguage(const QString &locale)
{
    if (locale.isEmpty()) {
        return;
    }
    // Formats that were following the language keep following it.
    if (m_formats.section('.', 0, 0) == m_language.section('.', 0, 0)) {
        m_formats = locale;
    }
    m_language = locale;
    applyLocale();
}

void Device::setFormats(const QString &locale)
{
    if (locale.isEmpty()) {
        return;
    }
    m_formats = locale;
    applyLocale();
}

// The rfkill switch of the NFC controller, /sys/class/rfkill/rfkillN; empty
// without one.
QString Device::nfcRfkill()
{
    for (int i = 0; i < 32; ++i) {
        const QString dir = QStringLiteral("/sys/class/rfkill/rfkill%1").arg(i);
        QFile type(dir + QStringLiteral("/type"));
        if (type.open(QIODevice::ReadOnly) && type.readAll().trimmed() == "nfc") {
            return dir;
        }
    }
    return {};
}

bool Device::nfcOn() const
{
    QFile soft(nfcRfkill() + QStringLiteral("/soft"));
    return soft.open(QIODevice::ReadOnly) && soft.readAll().trimmed() == "0";
}

// Through /dev/rfkill, which logind gives the session: the sysfs soft file
// takes writes only with CAP_NET_ADMIN, whatever its mode.
void Device::setNfcOn(bool on)
{
    const QString dir = nfcRfkill();
    bool ok = false;
    const uint idx = dir.mid(dir.lastIndexOf(QStringLiteral("rfkill")) + 6).toUInt(&ok);
    QFile dev(QStringLiteral("/dev/rfkill"));
    if (ok && dev.open(QIODevice::WriteOnly | QIODevice::Unbuffered)) {
        // struct rfkill_event: idx, type, op (RFKILL_OP_CHANGE), soft, hard
        struct {
            quint32 idx;
            quint8 type, op, soft, hard;
        } event = {idx, 0, 2, quint8(on ? 0 : 1), 0};
        static_assert(sizeof(event) == 8);
        dev.write(reinterpret_cast<const char *>(&event), sizeof(event));
    }
    emit nfcChanged();
}

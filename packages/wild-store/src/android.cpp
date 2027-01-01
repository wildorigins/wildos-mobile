#include "android.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocale>
#include <QSettings>
#include <QStandardPaths>
#include <QUrl>

namespace {
const QString SETUP = QStringLiteral("/usr/libexec/wildos-android/setup");
const QString GET_APP = QStringLiteral("/usr/libexec/wildos-android/get-app");
const QString LAUNCH = QStringLiteral("/usr/libexec/wildos-android/launch");
// The system's own updater adds and removes the extension that brings
// Waydroid and the helpers above (wildos-mobile-update).
const QString WILD_UPDATE = QStringLiteral("/usr/lib/wildos/update/wild-update");
// The helpers' own exit codes: stopped through standard input, and
// Android not there for what was asked.
const int CANCELLED = 130;

QString launchersDir()
{
    return QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation) + QStringLiteral("/applications");
}

QString launcherFor(const QString &package)
{
    return launchersDir() + QStringLiteral("/waydroid.") + package + QStringLiteral(".desktop");
}

QString sizeText(qint64 bytes)
{
    return QLocale().formattedDataSize(bytes, bytes >= 1000000000 ? 1 : 0, QLocale::DataSizeSIFormat);
}
}

Android::Android(QObject *parent)
    : QObject(parent)
{
    connect(&m_watcher, &QFileSystemWatcher::directoryChanged, this, [this] {
        watchLaunchers();
        scanApps();
    });
    watchLaunchers();
    scanApps();
    refresh();
}

Android::~Android()
{
    // A job is left to finish on its own: closing its input would stop it.
    for (QProcess *p : {m_proc, m_appProc, m_status}) {
        if (p) {
            p->disconnect(this);
        }
    }
}

const QList<Android::AppInfo> &Android::apps()
{
    static const QList<AppInfo> list = {
        {QStringLiteral("fdroid"), QStringLiteral("org.fdroid.fdroid"), QStringLiteral("F-Droid"),
         QObject::tr("Free and open source apps for Android")},
        {QStringLiteral("aurora"), QStringLiteral("com.aurora.store"), QStringLiteral("Aurora Store"),
         QObject::tr("Apps from Google Play, without a Google account")},
    };
    return list;
}

QString Android::state() const
{
    if (!m_job.isEmpty()) {
        return m_job == QLatin1String("remove") ? QStringLiteral("removing") : QStringLiteral("installing");
    }
    if (!m_checked) {
        return QStringLiteral("checking");
    }
    if (!m_waydroid && !m_extension) {
        return QStringLiteral("unavailable");
    }
    return m_ready ? QStringLiteral("ready") : QStringLiteral("absent");
}

QVariantMap Android::app(const QString &key) const
{
    for (const AppInfo &a : apps()) {
        if (a.key != key) {
            continue;
        }
        const bool working = m_appJob == key;
        QString icon = m_launchers.value(a.package);
        if (icon.isEmpty()) {
            const QString cached = QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation)
                + QStringLiteral("/wildos-android/icons/") + a.package + QStringLiteral(".png");
            if (QFileInfo::exists(cached)) {
                icon = QUrl::fromLocalFile(cached).toString();
            }
        }
        return {
            {QStringLiteral("key"), a.key},
            {QStringLiteral("package"), a.package},
            {QStringLiteral("name"), a.name},
            {QStringLiteral("summary"), a.summary},
            {QStringLiteral("installed"), m_launchers.contains(a.package)},
            {QStringLiteral("icon"), icon},
            {QStringLiteral("job"), working},
            {QStringLiteral("progress"), working ? m_appProgress : -1.0},
            {QStringLiteral("detail"), working ? m_appDetail : QString()},
            {QStringLiteral("error"), m_appErrors.value(key)},
        };
    }
    return {};
}

void Android::refresh()
{
    if (m_status) {
        return;
    }
    // With the extension merged, setup knows the rest. Without it, the
    // updater says whether this release has one to add; a system whose
    // updater does not know extensions (before the Android apps
    // extension) answers with an error, and Android apps are unavailable.
    const bool merged = QFileInfo::exists(SETUP);
    if (!merged && !QFileInfo::exists(WILD_UPDATE)) {
        m_checked = true;
        m_waydroid = m_extension = false;
        bump();
        return;
    }
    m_status = new QProcess(this);
    connect(m_status, &QProcess::finished, this, [this, merged](int code) {
        const QJsonObject s = QJsonDocument::fromJson(m_status->readAllStandardOutput()).object();
        m_status->deleteLater();
        m_status = nullptr;
        m_checked = true;
        if (merged) {
            m_waydroid = s.value(QStringLiteral("waydroid")).toBool();
            m_extension = true;
            m_ready = s.value(QStringLiteral("ready")).toBool();
            m_partial = s.value(QStringLiteral("partialBytes")).toInteger();
            m_download = s.value(QStringLiteral("downloadBytes")).toInteger();
            m_disk = s.value(QStringLiteral("diskBytes")).toInteger();
        } else {
            m_waydroid = false;
            m_ready = false;
            m_extension = code == 0 && s.value(QStringLiteral("available")).toBool();
            m_partial = s.value(QStringLiteral("partialBytes")).toInteger();
            m_download = 0;
            m_disk = 0;
            // Asked again once the network is back: the Store refreshes on
            // its own whenever it is shown.
            if (code == 0 && !s.value(QStringLiteral("available")).isBool()) {
                m_extension = true;
            }
        }
        bump();
    });
    if (merged) {
        m_status->start(SETUP, {QStringLiteral("status")});
    } else {
        m_status->start(WILD_UPDATE, {QStringLiteral("extension"), QStringLiteral("status"), QStringLiteral("android")});
    }
}

QProcess *Android::startJob(const QString &program, const QStringList &args)
{
    auto *proc = new QProcess(this);
    // Standard input stays open: closing it is how a job is stopped.
    proc->start(program, args, QIODevice::ReadWrite);
    return proc;
}

void Android::install()
{
    if (!m_job.isEmpty() || (!m_waydroid && !m_extension) || m_ready) {
        return;
    }
    m_job = QStringLiteral("install");
    m_error.clear();
    m_progress = -1;
    m_detail = tr("Getting ready");
    if (m_waydroid) {
        startSetupInstall();
        return;
    }
    m_phase = QStringLiteral("extension");
    m_proc = startJob(QStringLiteral("pkexec"), {WILD_UPDATE, QStringLiteral("extension"), QStringLiteral("add"),
                                                 QStringLiteral("android"), QStringLiteral("--stdin-cancel")});
    connect(m_proc, &QProcess::readyReadStandardOutput, this, [this] { readProgress(m_proc, false); });
    connect(m_proc, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        if (status == QProcess::NormalExit && code == 0 && QFileInfo::exists(SETUP)) {
            m_proc->deleteLater();
            m_proc = nullptr;
            m_waydroid = true;
            startSetupInstall();
            return;
        }
        finishJob(m_proc, code, status, true);
    });
    bump();
}

void Android::startSetupInstall()
{
    m_phase = QStringLiteral("images");
    m_detail = tr("Getting ready");
    m_proc = startJob(QStringLiteral("pkexec"), {SETUP, QStringLiteral("install"), QStringLiteral("--stdin-cancel")});
    connect(m_proc, &QProcess::readyReadStandardOutput, this, [this] { readProgress(m_proc, false); });
    connect(m_proc, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        finishJob(m_proc, code, status, true);
    });
    bump();
}

void Android::finishJob(QProcess *proc, int code, QProcess::ExitStatus status, bool allowCancel)
{
    const bool ok = status == QProcess::NormalExit && (code == 0 || (allowCancel && code == CANCELLED));
    m_error = ok ? QString() : failure(proc, code);
    proc->deleteLater();
    if (m_proc == proc) {
        m_proc = nullptr;
    }
    m_job.clear();
    m_phase.clear();
    m_detail.clear();
    m_progress = -1;
    bump();
    scanApps();
    refresh();
}

void Android::cancel()
{
    if (m_proc && m_job == QLatin1String("install")) {
        m_proc->closeWriteChannel();
        m_detail = tr("Stopping");
        bump();
    }
}

void Android::remove()
{
    if (!m_job.isEmpty()) {
        return;
    }
    cancelApp(m_appJob);
    m_job = QStringLiteral("remove");
    m_error.clear();
    m_progress = -1;
    m_detail = tr("Stopping Android");
    if (!QFileInfo::exists(SETUP)) {
        startExtensionRemove();
        return;
    }
    m_phase = QStringLiteral("images");
    m_proc = startJob(QStringLiteral("pkexec"), {SETUP, QStringLiteral("remove")});
    connect(m_proc, &QProcess::readyReadStandardOutput, this, [this] { readProgress(m_proc, false); });
    connect(m_proc, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        m_appErrors.clear();
        if (status == QProcess::NormalExit && code == 0) {
            m_proc->deleteLater();
            m_proc = nullptr;
            startExtensionRemove();
            return;
        }
        finishJob(m_proc, code, status, false);
    });
    bump();
}

void Android::startExtensionRemove()
{
    // Last, once Android and its images are gone: the extension takes
    // Waydroid and setup itself off the system.
    m_phase = QStringLiteral("extension");
    m_detail = tr("Removing Android and its apps");
    m_proc = startJob(QStringLiteral("pkexec"), {WILD_UPDATE, QStringLiteral("extension"), QStringLiteral("remove"),
                                                 QStringLiteral("android")});
    connect(m_proc, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        m_waydroid = false;
        m_ready = false;
        finishJob(m_proc, code, status, false);
    });
    bump();
}

void Android::clearError()
{
    m_error.clear();
    m_appErrors.clear();
    bump();
}

void Android::getApp(const QString &key)
{
    if (m_appProc || !m_ready || !m_job.isEmpty() || app(key).isEmpty()) {
        return;
    }
    m_appJob = key;
    m_appErrors.remove(key);
    m_appProgress = -1;
    m_appDetail = tr("Checking F-Droid’s app list");
    m_appProc = startJob(GET_APP, {key, QStringLiteral("--stdin-cancel")});
    connect(m_appProc, &QProcess::readyReadStandardOutput, this, [this] { readProgress(m_appProc, true); });
    connect(m_appProc, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        if (status != QProcess::NormalExit || (code != 0 && code != CANCELLED)) {
            m_appErrors.insert(m_appJob, failure(m_appProc, code));
        }
        m_appProc->deleteLater();
        m_appProc = nullptr;
        m_appJob.clear();
        m_appDetail.clear();
        m_appProgress = -1;
        scanApps();
        bump();
    });
    bump();
}

void Android::cancelApp(const QString &key)
{
    if (m_appProc && m_appJob == key) {
        m_appProc->closeWriteChannel();
        m_appDetail = tr("Stopping");
        bump();
    }
}

void Android::openApp(const QString &key)
{
    const QVariantMap a = app(key);
    if (!a.value(QStringLiteral("installed")).toBool()) {
        return;
    }
    // As wild-shell opens an Android app: through the launcher that starts
    // Android first and waits for it, outside any app scope.
    QProcess::startDetached(LAUNCH, {QStringLiteral("app"), QStringLiteral("launch"), a.value(QStringLiteral("package")).toString()},
                            QDir::homePath());
}

void Android::readProgress(QProcess *proc, bool forApp)
{
    while (proc->canReadLine()) {
        const QJsonObject line = QJsonDocument::fromJson(proc->readLine()).object();
        const QString stage = line.value(QStringLiteral("stage")).toString();
        const qint64 done = line.value(QStringLiteral("done")).toInteger();
        const qint64 total = line.value(QStringLiteral("total")).toInteger();
        const double fraction = total > 0 ? qBound(0.0, double(done) / double(total), 1.0) : -1;
        QString text;
        double progress = -1;
        if (stage == QLatin1String("check")) {
            text = tr("Getting ready");
        } else if (stage == QLatin1String("merge")) {
            text = tr("Adding Android to the system");
        } else if (stage == QLatin1String("remove")) {
            text = tr("Removing Android and its apps");
        } else if (stage == QLatin1String("download")) {
            text = total > 0 ? tr("Downloading, %1 of %2").arg(sizeText(done), sizeText(total)) : tr("Downloading");
            progress = fraction;
        } else if (stage == QLatin1String("verify")) {
            text = tr("Checking the download");
        } else if (stage == QLatin1String("extract")) {
            text = tr("Unpacking Android");
        } else if (stage == QLatin1String("init")) {
            text = tr("Setting up Android");
        } else if (stage == QLatin1String("stop")) {
            text = tr("Stopping Android");
        } else if (stage == QLatin1String("delete")) {
            text = tr("Removing Android and its apps");
        } else if (stage == QLatin1String("index")) {
            text = tr("Checking F-Droid’s app list");
            progress = fraction;
        } else if (stage == QLatin1String("start")) {
            text = tr("Starting Android");
        } else if (stage == QLatin1String("install")) {
            text = tr("Installing");
        } else {
            continue;
        }
        if (forApp) {
            m_appDetail = text;
            m_appProgress = progress;
        } else {
            m_detail = text;
            m_progress = progress;
        }
    }
    bump();
}

QString Android::failure(QProcess *proc, int code) const
{
    // pkexec: 126 means the person dismissed it or was refused, 127 not
    // authorised.
    if (code == 126 || code == 127) {
        return tr("Wild OS could not get permission to change this.");
    }
    const QStringList lines = QString::fromUtf8(proc->readAllStandardError()).trimmed().split(QLatin1Char('\n'));
    const QString last = lines.isEmpty() ? QString() : lines.last().trimmed();
    return last.isEmpty() || last.startsWith(QLatin1String("Traceback")) ? tr("That did not work. Try again.") : last;
}

// The Icon of a launcher's [Desktop Entry] group. QSettings read
// Waydroid's launchers wrongly: they carry a second Icon in an action group
// below, and the rows showed no icon at all.
static QString desktopIcon(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly | QIODevice::Text)) {
        return {};
    }
    bool main = false;
    while (!f.atEnd()) {
        const QString line = QString::fromUtf8(f.readLine()).trimmed();
        if (line.startsWith(QLatin1Char('['))) {
            if (main) {
                break;
            }
            main = line == QLatin1String("[Desktop Entry]");
        } else if (main && line.startsWith(QLatin1String("Icon="))) {
            return line.mid(5).trimmed();
        }
    }
    return {};
}

void Android::scanApps()
{
    QHash<QString, QString> found;
    for (const AppInfo &a : apps()) {
        const QString path = launcherFor(a.package);
        if (!QFileInfo::exists(path)) {
            continue;
        }
        const QString icon = desktopIcon(path);
        found.insert(a.package, icon.startsWith(QLatin1Char('/')) && QFileInfo::exists(icon)
                                    ? QUrl::fromLocalFile(icon).toString() : QString());
    }
    if (found != m_launchers) {
        m_launchers = found;
        bump();
    }
}

void Android::watchLaunchers()
{
    // The applications folder may not be there until Waydroid writes its
    // first launcher, so its parent is watched until it is.
    const QString dir = launchersDir();
    const QString watch = QFileInfo::exists(dir) ? dir : QFileInfo(dir).path();
    const QStringList now = m_watcher.directories();
    if (now != QStringList{watch}) {
        if (!now.isEmpty()) {
            m_watcher.removePaths(now);
        }
        if (QFileInfo::exists(watch)) {
            m_watcher.addPath(watch);
        }
    }
}

void Android::bump()
{
    ++m_revision;
    emit changed();
}

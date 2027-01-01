#pragma once

#include <QFileSystemWatcher>
#include <QHash>
#include <QObject>
#include <QProcess>
#include <QStringList>
#include <QVariantMap>

// Android apps in the Store (docs/android-apps.md): Android itself
// (Waydroid's container and its images) and the two app stores offered
// inside it, F-Droid and Aurora Store. Getting Android is two steps: the
// Android apps system extension, which brings Waydroid and wildos-android's
// helpers (wild-update extension add, through pkexec), then Android's
// images (setup install, through pkexec). Removing goes the other way.
// Every helper reports progress as JSON lines and stops when its standard
// input closes.
class Android : public QObject
{
    Q_OBJECT
    // checking: not known yet; unavailable: no Android apps extension for
    // this release (or a system too old to add one); absent; installing;
    // ready; removing.
    Q_PROPERTY(QString state READ state NOTIFY changed)
    // 0 to 1 while a download says how far it is, otherwise -1.
    Q_PROPERTY(double progress READ progress NOTIFY changed)
    // What the running job is doing, for the row's second line.
    Q_PROPERTY(QString detail READ detail NOTIFY changed)
    Q_PROPERTY(QString error READ error NOTIFY changed)
    // A download stopped part way: how much is there, out of how much.
    Q_PROPERTY(qint64 partialBytes READ partialBytes NOTIFY changed)
    Q_PROPERTY(qint64 downloadBytes READ downloadBytes NOTIFY changed)
    Q_PROPERTY(qint64 diskBytes READ diskBytes NOTIFY changed)
    Q_PROPERTY(int revision READ revision NOTIFY changed)

public:
    explicit Android(QObject *parent = nullptr);
    ~Android() override;

    QString state() const;
    double progress() const { return m_progress; }
    QString detail() const { return m_detail; }
    QString error() const { return m_error; }
    qint64 partialBytes() const { return m_partial; }
    qint64 downloadBytes() const { return m_download; }
    qint64 diskBytes() const { return m_disk; }
    int revision() const { return m_revision; }

    // fdroid or aurora: {key, package, name, summary, installed, icon,
    // job, progress, detail, error}. job is true while it is being got.
    Q_INVOKABLE QVariantMap app(const QString &key) const;
    Q_INVOKABLE void install();
    Q_INVOKABLE void cancel();
    Q_INVOKABLE void remove();
    Q_INVOKABLE void refresh();
    Q_INVOKABLE void clearError();
    Q_INVOKABLE void getApp(const QString &key);
    Q_INVOKABLE void cancelApp(const QString &key);
    Q_INVOKABLE void openApp(const QString &key);

signals:
    void changed();

private:
    struct AppInfo
    {
        QString key, package, name, summary;
    };
    static const QList<AppInfo> &apps();

    QProcess *startJob(const QString &program, const QStringList &args);
    void startSetupInstall();
    void startExtensionRemove();
    void finishJob(QProcess *proc, int code, QProcess::ExitStatus status, bool allowCancel);
    void readProgress(QProcess *proc, bool forApp);
    QString failure(QProcess *proc, int code) const;
    void scanApps();
    void watchLaunchers();
    void bump();

    bool m_checked = false;
    bool m_waydroid = false; // the extension is merged: setup is there
    bool m_extension = false; // it can be added from the update server
    QString m_phase; // extension or images, while installing; images or extension, removing
    bool m_ready = false;
    QString m_job; // install or remove, while one runs
    double m_progress = -1;
    QString m_detail;
    QString m_error;
    qint64 m_partial = 0;
    qint64 m_download = 0;
    qint64 m_disk = 0;
    int m_revision = 0;
    QProcess *m_proc = nullptr;
    QProcess *m_status = nullptr;

    QString m_appJob; // the app being got
    double m_appProgress = -1;
    QString m_appDetail;
    QProcess *m_appProc = nullptr;
    QHash<QString, QString> m_appErrors;
    QHash<QString, QString> m_launchers; // package -> its icon, once installed
    QFileSystemWatcher m_watcher;
};

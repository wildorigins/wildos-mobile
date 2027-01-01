// The phone itself: battery (UPower), screen brightness (logind), the
// screen-off delay (GNOME session idle delay, which the settings daemons
// act on), the language and regional formats, and what is installed.
#pragma once

#include <QObject>
#include <QTimer>
#include <QVariantList>

class Device : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool hasBattery READ hasBattery NOTIFY batteryChanged)
    Q_PROPERTY(int batteryPercent READ batteryPercent NOTIFY batteryChanged)
    Q_PROPERTY(bool charging READ charging NOTIFY batteryChanged)
    Q_PROPERTY(bool onMains READ onMains NOTIFY batteryChanged)
    Q_PROPERTY(QString batterySummary READ batterySummary NOTIFY batteryChanged)
    Q_PROPERTY(QString batteryDetail READ batteryDetail NOTIFY batteryChanged)
    // Under the level on Settings > Battery: "Until 21:40", "Full by 14:20".
    Q_PROPERTY(QString batteryUntil READ batteryUntil NOTIFY batteryChanged)
    // The battery's full charge against its design, from the fuel gauge
    // (UPower when the gauge has no sysfs pair); empty when neither reports it.
    Q_PROPERTY(QString batteryHealth READ batteryHealth NOTIFY batteryChanged)
    Q_PROPERTY(bool hasPowerSaver READ hasPowerSaver NOTIFY batteryChanged)
    Q_PROPERTY(bool powerSaver READ powerSaver NOTIFY batteryChanged)

    Q_PROPERTY(bool hasBacklight READ hasBacklight CONSTANT)
    // An NFC controller with an rfkill switch (the OnePlus 6T's PN553).
    Q_PROPERTY(bool hasNfc READ hasNfc CONSTANT)
    Q_PROPERTY(bool nfcOn READ nfcOn NOTIFY nfcChanged)
    Q_PROPERTY(int brightness READ brightness NOTIFY displayChanged)
    Q_PROPERTY(int screenOffSeconds READ screenOffSeconds NOTIFY displayChanged)

    // The language (LANG) and the regional formats (LC_TIME and the other
    // format categories) as locale ids such as de_DE.UTF-8: written for the
    // user's session (environment.d), the phone (localed) and
    // AccountsService, and used from the next start.
    Q_PROPERTY(QString language READ language NOTIFY languageChanged)
    Q_PROPERTY(QString languageName READ languageName NOTIFY languageChanged)
    Q_PROPERTY(QVariantList languages READ languages CONSTANT)
    Q_PROPERTY(QString formats READ formats NOTIFY languageChanged)
    Q_PROPERTY(QString formatsName READ formatsName NOTIFY languageChanged)
    Q_PROPERTY(QVariantList formatLocales READ formatLocales CONSTANT)
    Q_PROPERTY(QString localeError READ localeError NOTIFY languageChanged)

    Q_PROPERTY(QString osName READ osName CONSTANT)
    Q_PROPERTY(QString wildVersion READ wildVersion CONSTANT)
    Q_PROPERTY(QString model READ model CONSTANT)
    Q_PROPERTY(QString kernel READ kernel CONSTANT)
    Q_PROPERTY(bool encrypted READ encrypted CONSTANT)
    // When the running system image was made: the image is read-only and
    // whole, so this is the date of the security fixes it carries.
    Q_PROPERTY(QString systemDate READ systemDate CONSTANT)
public:
    explicit Device(QObject *parent = nullptr);

    bool hasBattery() const { return m_hasBattery; }
    int batteryPercent() const { return m_percent; }
    bool charging() const { return m_charging; }
    bool onMains() const { return m_onMains; }
    QString batterySummary() const;
    QString batteryDetail() const;
    QString batteryUntil() const;
    QString batteryHealth() const;
    bool hasPowerSaver() const { return m_hasPowerSaver; }
    bool powerSaver() const { return m_powerSaver; }
    Q_INVOKABLE void setPowerSaver(bool on);

    bool hasBacklight() const { return !m_backlight.isEmpty(); }
    int brightness() const { return m_brightness; }
    int screenOffSeconds() const { return m_screenOff; }
    Q_INVOKABLE void setBrightness(int percent);
    Q_INVOKABLE void setScreenOffSeconds(int seconds);

    bool hasNfc() const { return !nfcRfkill().isEmpty(); }
    bool nfcOn() const;
    Q_INVOKABLE void setNfcOn(bool on);

    QString language() const { return m_language; }
    QString languageName() const { return nameFor(m_language); }
    QVariantList languages() const;
    Q_INVOKABLE void setLanguage(const QString &locale);
    QString formats() const { return m_formats; }
    QString formatsName() const { return nameFor(m_formats); }
    QVariantList formatLocales() const;
    Q_INVOKABLE void setFormats(const QString &locale);
    QString localeError() const { return m_localeError; }

    QString osName() const { return m_osName; }
    QString wildVersion() const { return m_wildVersion; }
    QString model() const { return m_model; }
    QString kernel() const { return m_kernel; }
    bool encrypted() const { return m_encrypted; }
    QString systemDate() const { return m_systemDate; }

signals:
    void batteryChanged();
    void nfcChanged();
    void displayChanged();
    void languageChanged();

private slots:
    void refreshBattery();

private:
    static QString nameFor(const QString &locale);
    static QString nfcRfkill();
    // A date, a time and a number as the locale writes them.
    static QString sampleFor(const QString &locale);
    static QStringList generatedLocales();
    static QVariantList sortedNames(QStringList locales, const QString &current);
    static QString userLocaleFile();
    QString userPath() const;
    void readLocale();
    void applyLocale();

    bool m_hasBattery = false;
    bool m_onMains = true;
    int m_percent = 0;
    bool m_charging = false;
    qlonglong m_toEmpty = 0;
    qlonglong m_toFull = 0;
    double m_capacity = 0;
    bool m_hasPowerSaver = false;
    bool m_powerSaver = false;
    QString m_ppd;
    QString m_ppdPath;

    QString m_backlight;
    int m_backlightMax = 0;
    int m_brightness = 0;
    int m_screenOff = 300;

    QString m_language;
    mutable QVariantList m_languages;
    mutable QString m_languagesFor;
    QString m_formats;
    QString m_localeError;
    QString m_osName;
    QString m_wildVersion;
    QString m_model;
    QString m_kernel;
    bool m_encrypted = false;
    QString m_systemDate;
};

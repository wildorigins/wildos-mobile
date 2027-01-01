// Phone state the shell shows and controls: battery, Wi-Fi, hotspot,
// Bluetooth, brightness, volume, ringer, torch, lock state. Everything goes
// through the system's own services (UPower, NetworkManager, BlueZ, logind,
// WirePlumber, feedbackd); the shell holds no privileges of its own.
//
// Nothing here waits on the GUI thread, which draws every frame: D-Bus calls
// are asynchronous, values come from the services' own change signals,
// GSettings is read in process, and the volume is read by a helper process
// that reports back when it is done.
#pragma once

#include "chargerpolicy.h"

#include <QFileSystemWatcher>
#include <QObject>
#include <QElapsedTimer>
#include <QProcess>
#include <QQuickWindow>
#include <QSettings>
#include <QTimer>
#include <QVariantMap>

class GSetting;
class QVariantAnimation;

class System : public QObject
{
    Q_OBJECT
    Q_PROPERTY(int battery READ battery NOTIFY batteryChanged)
    Q_PROPERTY(bool charging READ charging NOTIFY batteryChanged)
    Q_PROPERTY(bool hasBattery READ hasBattery NOTIFY batteryChanged)
    Q_PROPERTY(bool hasWifi READ hasWifi NOTIFY networkChanged)
    Q_PROPERTY(bool wifiEnabled READ wifiEnabled WRITE setWifiEnabled NOTIFY networkChanged)
    Q_PROPERTY(bool wifiConnected READ wifiConnected NOTIFY networkChanged)
    Q_PROPERTY(QString networkName READ networkName NOTIFY networkChanged)
    Q_PROPERTY(QString wifiName READ wifiName NOTIFY networkChanged)
    Q_PROPERTY(bool hotspot READ hotspot WRITE setHotspot NOTIFY networkChanged)
    Q_PROPERTY(bool hasBluetooth READ hasBluetooth NOTIFY bluetoothChanged)
    Q_PROPERTY(bool bluetoothEnabled READ bluetoothEnabled WRITE setBluetoothEnabled NOTIFY bluetoothChanged)
    Q_PROPERTY(bool hasBrightness READ hasBrightness CONSTANT)
    Q_PROPERTY(int brightness READ brightness WRITE setBrightness NOTIFY brightnessChanged)
    Q_PROPERTY(bool hasVolume READ hasVolume NOTIFY volumeChanged)
    Q_PROPERTY(int volume READ volume WRITE setVolume NOTIFY volumeChanged)
    Q_PROPERTY(bool muted READ muted WRITE setMuted NOTIFY volumeChanged)
    Q_PROPERTY(QString ringer READ ringer WRITE setRinger NOTIFY ringerChanged)
    Q_PROPERTY(bool torch READ torch WRITE setTorch NOTIFY torchChanged)
    Q_PROPERTY(bool hasTorch READ hasTorch CONSTANT)
    Q_PROPERTY(bool rotationLocked READ rotationLocked WRITE setRotationLocked NOTIFY settingsChanged)
    Q_PROPERTY(bool cameraAllowed READ cameraAllowed WRITE setCameraAllowed NOTIFY settingsChanged)
    Q_PROPERTY(bool microphoneAllowed READ microphoneAllowed WRITE setMicrophoneAllowed NOTIFY settingsChanged)
    Q_PROPERTY(bool locationAllowed READ locationAllowed WRITE setLocationAllowed NOTIFY settingsChanged)
    Q_PROPERTY(bool doNotDisturb READ doNotDisturb WRITE setDoNotDisturb NOTIFY settingsChanged)
    Q_PROPERTY(bool reducedMotion READ reducedMotion NOTIFY settingsChanged)
    // True once per start: the disk PIN was typed just before this session
    // (wildos-pin-sync leaves a root-owned token, which the boot hand-over
    // deletes once this shell is up), so the shell opens unlocked instead of
    // asking for the same PIN again, and counts it as the PIN typed.
    Q_PROPERTY(bool startUnlocked READ startUnlocked CONSTANT)
    // The status bar (Status bar board): what is connected or in use now.
    Q_PROPERTY(int wifiStrength READ wifiStrength NOTIFY networkChanged)
    Q_PROPERTY(bool online READ online NOTIFY networkChanged)
    Q_PROPERTY(bool vpn READ vpn NOTIFY networkChanged)
    Q_PROPERTY(bool bluetoothConnected READ bluetoothConnected NOTIFY bluetoothChanged)
    Q_PROPERTY(bool locationInUse READ locationInUse NOTIFY inUseChanged)
    Q_PROPERTY(bool cameraInUse READ cameraInUse NOTIFY inUseChanged)
    Q_PROPERTY(bool microphoneInUse READ microphoneInUse NOTIFY inUseChanged)
public:
    explicit System(QObject *parent = nullptr);

    int battery() const { return m_battery; }
    bool charging() const { return m_charging; }
    bool hasBattery() const { return m_hasBattery; }
    // UPower's OnBattery: false on the charger and on machines with no battery.
    bool onBattery() const { return m_onBattery; }
    // On a charger that keeps up: false on battery, and also when plugged
    // into a source too weak to stop the battery draining.
    bool chargerKeepsUp() const { return chargerpolicy::chargerKeepsUp(m_onBattery, m_hasBattery, m_batteryState); }
    bool hasWifi() const { return !m_wifiDevice.isEmpty(); }
    bool wifiEnabled() const { return m_wifiEnabled; }
    bool wifiConnected() const { return m_wifiConnected; }
    QString networkName() const { return m_networkName; }
    QString wifiName() const { return m_wifiName; }
    bool hotspot() const { return m_hotspot; }
    bool hasBluetooth() const { return !m_btAdapter.isEmpty(); }
    bool bluetoothEnabled() const { return m_bluetooth; }
    bool hasBrightness() const { return !m_backlight.isEmpty(); }
    int brightness() const { return m_brightness; }
    bool hasVolume() const { return m_hasVolume; }
    int volume() const { return m_volume; }
    bool muted() const { return m_muted; }
    QString ringer() const { return m_ringer; }
    bool torch() const { return m_torch; }
    bool hasTorch() const { return !m_torchLed.isEmpty(); }
    // The rear LED lit for a moment without changing the torch's own state
    // (flash notifications).
    void pulseTorch(bool on) { setLed("leds", m_torchLed, on ? uint(m_torchMax) : 0); }
    bool rotationLocked() const;
    bool cameraAllowed() const;
    bool microphoneAllowed() const;
    bool locationAllowed() const;
    bool doNotDisturb() const;
    bool reducedMotion() const { return m_reducedMotion; }
    bool startUnlocked() const { return m_startUnlocked; }
    int wifiStrength() const { return m_wifiStrength; }
    bool online() const { return m_online; }
    bool vpn() const { return m_vpn; }
    bool bluetoothConnected() const { return m_bluetoothConnected; }
    bool locationInUse() const { return m_locationInUse; }
    bool cameraInUse() const { return m_cameraInUse; }
    bool microphoneInUse() const { return m_microphoneInUse; }

    void setWifiEnabled(bool on);
    void setHotspot(bool on);
    void setBluetoothEnabled(bool on);
    void setBrightness(int percent);
    void setVolume(int percent);
    void setMuted(bool on);
    void setRinger(const QString &mode);
    void setTorch(bool on);
    // The camera, microphone and Wi-Fi signal poll runs only while the
    // screen is on, and slower under Battery saver (main.cpp).
    void setScreenOn(bool on);
    void setSaver(bool on);
    void setRotationLocked(bool on);
    void setCameraAllowed(bool on);
    void setMicrophoneAllowed(bool on);
    void setLocationAllowed(bool on);
    void setDoNotDisturb(bool on);

    // Lowers the backlight before the screen turns off without changing the
    // brightness the user chose; false puts it back.
    void setDimmed(bool dimmed);
    // The always-on display's backlight: as low as the panel goes and still
    // shows, or back to the person's level.
    void setAodBacklight(bool on);
    // Adaptive brightness: the level follows the room, without counting as
    // the person's choice (that would be learnt back as their preference).
    void setAdaptiveBrightness(int percent);
    bool adaptiveBrightness() const;
    int adaptiveOffset() const;
    void setAdaptiveOffset(int percent);

    // Hardware volume keys: +1 up, -1 down, 0 mute.
    Q_INVOKABLE void volumeKey(int direction);

    // Tells logind whether the session is locked; USB data follows this.
    Q_INVOKABLE void setLocked(bool locked);
    // Watches for the first frame of the start-up window (frameSwapped comes
    // from the render thread, so not in QML). Once it is on screen the boot
    // hand-over (wild-boot-handover) ends Plymouth and the start-unlocked
    // token, and firstFrameShown follows.
    Q_INVOKABLE void noteFirstFrame(QQuickWindow *window);
    Q_INVOKABLE void powerOff();
    Q_INVOKABLE void reboot();

signals:
    void batteryChanged();
    void networkChanged();
    void inUseChanged();
    void bluetoothChanged();
    void brightnessChanged();
    // The person moved the brightness themselves.
    void brightnessChosen(int percent);
    void volumeChanged();
    void ringerChanged();
    void torchChanged();
    void settingsChanged();
    void firstFrameShown();

private slots:
    void locationPropertiesChanged();
    void batteryPropertiesChanged(const QString &iface, const QVariantMap &changed,
                                  const QStringList &invalidated);
    void upowerPropertiesChanged(const QString &iface, const QVariantMap &changed,
                                 const QStringList &invalidated);
    void adapterPropertiesChanged(const QString &iface, const QVariantMap &changed,
                                  const QStringList &invalidated);
    void bluezObjectsChanged();
    void scheduleNetwork();
    void refreshVolume();
    void writeVolume();

private:
    void refreshBattery();
    void applyBattery(const QVariantMap &props);
    void refreshNetwork();
    void readWifiDevice(int generation, const QString &primary);
    void refreshBluetooth();
    void setAdapter(const QString &adapter);
    void findBacklight();
    void setLed(const QString &subsystem, const QString &name, uint value);
    void watchSettings();
    void settingsFileChanged();
    void watchAudio();
    void startAudioEvents();
    void refreshRinger();
    void refreshMotion();
    void setShellValue(const QString &key, bool on);

    bool m_onBattery = false;
    int m_battery = 100;
    bool m_charging = false;
    unsigned m_batteryState = 0;
    bool m_hasBattery = false;
    QString m_wifiDevice;
    bool m_wifiEnabled = false;
    bool m_wifiConnected = false;
    QString m_networkName;
    QString m_wifiName;
    bool m_hotspot = false;
    QString m_hotspotConnection;
    QString m_btAdapter;
    bool m_bluetooth = false;
    int m_brightness = 64;
    bool m_dimmed = false;
    bool m_hasVolume = false;
    int m_volume = 50;
    bool m_muted = false;
    QString m_ringer = QStringLiteral("ring");
    bool m_torch = false;
    bool m_reducedMotion = false;
    bool m_startUnlocked = false;
    int m_wifiStrength = 0;
    bool m_online = false;
    bool m_vpn = false;
    bool m_bluetoothConnected = false;
    bool m_locationInUse = false;
    bool m_cameraInUse = false;
    bool m_microphoneInUse = false;
    QTimer m_statusPoll;
    int m_wifiPolls = 0;
    bool m_screenOn = true;
    bool m_saver = false;
    void updateStatusPoll();
    void readVpn(const QVariant &activeConnections);
    void readBluetoothConnected();
    void readLocationInUse();
    void scanDevicesInUse();
    QString m_backlight;
    int m_backlightMax = 0;
    QString m_torchLed;
    int m_torchMax = 0;
    void applyBrightness(int percent);

    QSettings m_settings;
    QFileSystemWatcher m_settingsWatcher;
    QTimer m_settingsDebounce;
    QTimer m_volumeDebounce;
    QTimer m_networkDebounce;
    int m_networkGeneration = 0;
    int m_bluetoothGeneration = 0;
    QProcess m_audioEvents;
    QProcess *m_volumeRead = nullptr;
    bool m_volumeAgain = false;
    QProcess *m_volumeWrite = nullptr;
    bool m_volumeWriteAgain = false;
    QElapsedTimer m_volumeSetAt;
    int m_audioRestarts = 0;
    GSetting *m_ringerSetting = nullptr;
    GSetting *m_motionSetting = nullptr;
    // The backlight level on the panel now, which the dim ramps from.
    int m_shownBacklight = 0;
    QVariantAnimation *m_dimRamp = nullptr;
};

#pragma once

#include <QColor>
#include <QFileSystemWatcher>
#include <QObject>
#include <QProcess>
#include <QTimer>

// The window's look: Omarchy's accent, Hyprland's corner rounding, and a
// light or dark palette of colour tokens that every QML file binds to.
class Theme : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString accent READ accent NOTIFY changed)
    Q_PROPERTY(QString accentForeground READ accentForeground NOTIFY changed)
    // The accent darkened or lightened until it reads as text on a panel.
    Q_PROPERTY(QColor accentText READ accentText NOTIFY paletteChanged)
    Q_PROPERTY(int radius READ radius NOTIFY changed)
    // "system", "light" or "dark", saved between runs; dark is what it resolves to.
    Q_PROPERTY(QString mode READ mode WRITE setMode NOTIFY paletteChanged)
    Q_PROPERTY(bool dark READ dark NOTIFY paletteChanged)

    Q_PROPERTY(QColor window READ window NOTIFY paletteChanged)
    Q_PROPERTY(QColor sidebar READ sidebar NOTIFY paletteChanged)
    Q_PROPERTY(QColor panel READ panel NOTIFY paletteChanged)
    Q_PROPERTY(QColor panelRaised READ panelRaised NOTIFY paletteChanged)
    Q_PROPERTY(QColor border READ border NOTIFY paletteChanged)
    Q_PROPERTY(QColor track READ track NOTIFY paletteChanged)
    Q_PROPERTY(QColor text READ text NOTIFY paletteChanged)
    Q_PROPERTY(QColor dim READ dim NOTIFY paletteChanged)
    Q_PROPERTY(QColor faint READ faint NOTIFY paletteChanged)
    Q_PROPERTY(QColor hover READ hover NOTIFY paletteChanged)
    Q_PROPERTY(QColor selected READ selected NOTIFY paletteChanged)
    Q_PROPERTY(QColor graphBack READ graphBack NOTIFY paletteChanged)
    Q_PROPERTY(QColor frame READ frame NOTIFY paletteChanged)
    Q_PROPERTY(QColor grid READ grid NOTIFY paletteChanged)
    Q_PROPERTY(QColor cache READ cache NOTIFY paletteChanged)
    Q_PROPERTY(QColor cpu READ cpu NOTIFY paletteChanged)
    Q_PROPERTY(QColor gpu READ gpu NOTIFY paletteChanged)
    Q_PROPERTY(QColor vram READ vram NOTIFY paletteChanged)
    Q_PROPERTY(QColor npu READ npu NOTIFY paletteChanged)
    Q_PROPERTY(QColor disk READ disk NOTIFY paletteChanged)
    Q_PROPERTY(QColor net READ net NOTIFY paletteChanged)
    Q_PROPERTY(QColor warn READ warn NOTIFY paletteChanged)
    Q_PROPERTY(QColor bad READ bad NOTIFY paletteChanged)
    Q_PROPERTY(QColor good READ good NOTIFY paletteChanged)
    Q_PROPERTY(QColor kernel READ kernel NOTIFY paletteChanged)
    Q_PROPERTY(QColor temperature READ temperature NOTIFY paletteChanged)

public:
    explicit Theme(const QString &currentDirectory = {}, QObject *parent = nullptr, const QString &hyprctl = {});
    ~Theme() override;

    QString accent() const { return m_accent; }
    QString accentForeground() const;
    QColor accentText() const;
    // Hyprland's rounding when it has one, else soft 8 px corners.
    int radius() const { return m_rounding > 0 ? m_rounding : 8; }

    QString mode() const { return m_mode; }
    // save = false is for AUSPEX_THEME (screenshots): it doesn't touch the settings.
    void setMode(const QString &mode, bool save = true);
    Q_INVOKABLE void cycleMode();
    bool dark() const;

    // Dark: slightly blue-tinted neutrals. Light: a cool off-white window,
    // white panels, and data colours dark enough for 4.5:1 text on them.
    QColor window() const { return pick("#0b0c10", "#f3f4f7"); }
    QColor sidebar() const { return pick("#0f1116", "#eceef2"); }
    QColor panel() const { return pick("#13151b", "#ffffff"); }
    QColor panelRaised() const { return pick("#1a1d25", "#f5f6f9"); }
    QColor border() const { return pick("#252834", "#dcdfe6"); }
    QColor track() const { return pick("#222530", "#e4e7ed"); }
    QColor text() const { return pick("#ebedf2", "#16181d"); }
    QColor dim() const { return pick("#9094a3", "#4f5462"); }
    QColor faint() const { return pick("#7a7f91", "#6a6f7e"); }
    QColor hover() const { return pick("#0affffff", "#0a16181d"); }
    QColor selected() const { return pick("#14ffffff", "#1416181d"); }
    QColor graphBack() const { return pick("#0e1117", "#f8f9fb"); }
    QColor frame() const { return pick("#6156b6f7", "#590b6bbf"); }
    QColor grid() const { return pick("#2256b6f7", "#1a0b6bbf"); }
    QColor cache() const { return pick("#3a3d4c", "#b9bfcc"); }
    QColor cpu() const { return pick("#56b6f7", "#0b6bbf"); }
    QColor gpu() const { return pick("#ff8a4c", "#b8480b"); }
    QColor vram() const { return pick("#c58af9", "#7c3fc4"); }
    QColor npu() const { return pick("#5fd7a7", "#0b7a55"); }
    QColor disk() const { return pick("#e5c07b", "#7f5c00"); }
    QColor net() const { return pick("#5fd7a7", "#0b7a55"); }
    QColor warn() const { return pick("#f5a524", "#9a5b00"); }
    QColor bad() const { return pick("#ef5d5d", "#c42b2b"); }
    QColor good() const { return pick("#5fd7a7", "#147a4b"); }
    QColor kernel() const { return pick("#ef5d5d", "#c42b2b"); }
    QColor temperature() const { return pick("#f5a524", "#a35400"); }

    static QString readAccent(const QString &path);
    static double contrast(const QColor &a, const QColor &b);

signals:
    void changed();
    void paletteChanged();

private:
    QColor pick(const char *darkColor, const char *lightColor) const { return QColor(dark() ? darkColor : lightColor); }
    void reload();
    void refreshRounding();

    QString m_directory;
    QString m_accent = "#FFD60A";
    QString m_mode = "system";
    bool m_omarchy = false, m_omarchyLight = false;
    QFileSystemWatcher m_watcher;
    QTimer m_debounce;
    QString m_hyprctl;
    int m_rounding = 0;
    QProcess m_roundingProcess;
    QTimer m_roundingPoll, m_roundingTimeout;
};

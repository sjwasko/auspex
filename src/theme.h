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
    // shadcn/ui's radius scale: cards take radius, controls md, small keys sm.
    Q_PROPERTY(int radius READ radius NOTIFY changed)
    Q_PROPERTY(int radiusMd READ radiusMd NOTIFY changed)
    Q_PROPERTY(int radiusSm READ radiusSm NOTIFY changed)
    // "system", "light" or "dark", saved between runs; dark is what it resolves to.
    Q_PROPERTY(QString mode READ mode WRITE setMode NOTIFY paletteChanged)
    Q_PROPERTY(bool dark READ dark NOTIFY paletteChanged)

    Q_PROPERTY(QColor window READ window NOTIFY paletteChanged)
    Q_PROPERTY(QColor sidebar READ sidebar NOTIFY paletteChanged)
    Q_PROPERTY(QColor panel READ panel NOTIFY paletteChanged)
    Q_PROPERTY(QColor panelRaised READ panelRaised NOTIFY paletteChanged)
    Q_PROPERTY(QColor border READ border NOTIFY paletteChanged)
    Q_PROPERTY(QColor input READ input NOTIFY paletteChanged)
    Q_PROPERTY(QColor ring READ ring NOTIFY paletteChanged)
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
    int radiusMd() const { return qRound(radius() * .8); }
    int radiusSm() const { return qRound(radius() * .6); }

    QString mode() const { return m_mode; }
    // save = false is for AUSPEX_THEME (screenshots): it doesn't touch the settings.
    void setMode(const QString &mode, bool save = true);
    Q_INVOKABLE void cycleMode();
    bool dark() const;

    // The greys are shadcn/ui's neutral theme (ui.shadcn.com/docs/theming):
    // window is its background, panel its card and popover, panelRaised its
    // muted, dim its muted-foreground, hover and selected its accent. The
    // primary colour is Omarchy's accent. Greys used for text, and the focus
    // ring, are a step stronger than shadcn's so they hold 4.5:1 and 3:1.
    QColor window() const { return pick("#0a0a0a", "#ffffff"); }
    QColor sidebar() const { return pick("#171717", "#fafafa"); }
    QColor panel() const { return pick("#171717", "#ffffff"); }
    QColor panelRaised() const { return pick("#1f1f1f", "#f5f5f5"); }
    QColor border() const { return pick("#2e2e2e", "#e5e5e5"); }
    QColor input() const { return pick("#3a3a3a", "#d4d4d4"); }
    QColor ring() const { return pick("#a1a1a1", "#737373"); }
    QColor track() const { return pick("#262626", "#e9e9e9"); }
    QColor text() const { return pick("#fafafa", "#0a0a0a"); }
    QColor dim() const { return pick("#a1a1a1", "#525252"); }
    QColor faint() const { return pick("#8a8a8a", "#6b6b6b"); }
    QColor hover() const { return pick("#0dffffff", "#0a000000"); }
    QColor selected() const { return pick("#1affffff", "#14000000"); }
    QColor graphBack() const { return pick("#0f0f0f", "#fafafa"); }
    QColor frame() const { return pick("#6156b6f7", "#590b6bbf"); }
    QColor grid() const { return pick("#2256b6f7", "#1a0b6bbf"); }
    QColor cache() const { return pick("#404040", "#bdbdbd"); }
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

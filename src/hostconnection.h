#pragma once

#include <QByteArray>
#include <QHash>
#include <QObject>
#include <QProcess>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>

#include <cmath>

// One watched machine. Starts the bundled agent there over SSH (or locally
// for "localhost"), reads its JSON lines, and keeps a short history of the
// numbers the graphs draw. Reconnects on its own with a growing delay.
class HostConnection : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString name READ name CONSTANT)
    Q_PROPERTY(QString status READ status NOTIFY statusChanged)
    Q_PROPERTY(QString error READ error NOTIFY statusChanged)
    Q_PROPERTY(bool paused READ paused WRITE setPaused NOTIFY pausedChanged)
    Q_PROPERTY(QVariantMap hello READ hello NOTIFY helloChanged)
    Q_PROPERTY(QVariantMap sample READ sample NOTIFY sampleChanged)
    Q_PROPERTY(qint64 lastUpdate READ lastUpdate NOTIFY sampleChanged)
    Q_PROPERTY(QVariantList cpuHistory READ cpuHistory NOTIFY sampleChanged)
    Q_PROPERTY(QVariantList gpuHistory READ gpuHistory NOTIFY sampleChanged)
    Q_PROPERTY(QVariantList gpuMemoryHistory READ gpuMemoryHistory NOTIFY sampleChanged)
    Q_PROPERTY(QVariantList powerHistory READ powerHistory NOTIFY sampleChanged)
    Q_PROPERTY(QVariantList npuHistory READ npuHistory NOTIFY sampleChanged)
    // Every other series the detail pages graph, keyed by name (see
    // HostConnection::handleLine), plus one history per CPU thread and the
    // throttle reasons active at each sample.
    Q_PROPERTY(QVariantMap histories READ histories NOTIFY sampleChanged)
    Q_PROPERTY(QVariantList threadHistory READ threadHistory NOTIFY sampleChanged)
    Q_PROPERTY(QVariantList throttleHistory READ throttleHistory NOTIFY sampleChanged)
    Q_PROPERTY(QVariantList threadKernelHistory READ threadKernelHistory NOTIFY sampleChanged)
    // Counts every sample received, so graph gridlines can scroll with time.
    Q_PROPERTY(int sampleCount READ sampleCount NOTIFY sampleChanged)
    // Watching as root through sudo, with the password the user gave for
    // this session; elevationError says why the last attempt failed.
    Q_PROPERTY(bool elevated READ elevated NOTIFY elevationChanged)
    Q_PROPERTY(bool elevating READ elevating NOTIFY elevationChanged)
    Q_PROPERTY(QString elevationError READ elevationError NOTIFY elevationChanged)
    // Alert episodes: one per reason, from the first sample that shows it to
    // QuietMs after the last. A reason that comes back within that time adds
    // a burst instead of a new episode, so a limit flickering on and off every
    // second is one episode. Maps as described in BRIEF.md (Episode map).
    // activeEpisodes changes when an episode opens, closes or adds a burst;
    // its peaks refresh at most every PeakRefreshMs.
    Q_PROPERTY(QVariantList activeEpisodes READ activeEpisodes NOTIFY activeEpisodesChanged)
    Q_PROPERTY(QVariantList recentEpisodes READ recentEpisodes NOTIFY recentEpisodesChanged)

public:
    static constexpr int HistoryLength = 120;
    // Limits on what a watched host can send: a line, a string, a list, and
    // the CPU threads we keep a history for.
    static constexpr int MaxLine = 1 << 20;
    static constexpr int MaxString = 256;
    static constexpr int MaxList = 1024;
    static constexpr int MaxThreads = 1024;
    static constexpr qint64 QuietMs = 10000;
    static constexpr qint64 PeakRefreshMs = 5000;
    // A PL4 (peak power) limit is an alert only once it has lasted this long.
    static constexpr qint64 BriefMs = 60000;
    static constexpr int MaxRecentEpisodes = 200;
    // Strings trimmed to MaxString with control characters removed, lists to
    // MaxList; applied to everything the agent sends before it's used.
    static QVariant sanitized(const QVariant &value, int depth = 0);

    explicit HostConnection(const QString &name, QObject *parent = nullptr);
    ~HostConnection() override;

    QString name() const { return m_name; }
    QString status() const { return m_status; }
    QString error() const { return m_error; }
    bool paused() const { return m_paused; }
    void setPaused(bool paused);
    QVariantMap hello() const { return m_hello; }
    QVariantMap sample() const { return m_sample; }
    qint64 lastUpdate() const { return m_lastUpdate; }
    QVariantList cpuHistory() const { return toList(m_cpu); }
    QVariantList gpuHistory() const { return toList(m_gpu); }
    QVariantList gpuMemoryHistory() const { return toList(m_gpuMemory); }
    QVariantList powerHistory() const { return toList(m_power); }
    QVariantList npuHistory() const { return toList(m_npu); }
    QVariantMap histories() const;
    QVariantList threadHistory() const;
    QVariantList throttleHistory() const;
    QVariantList threadKernelHistory() const;
    int sampleCount() const { return m_sampleCount; }
    QVariantList activeEpisodes() const;
    QVariantList recentEpisodes() const { return m_recent; }

    // The program and arguments that start the agent for a host.
    static QStringList command(const QString &host, QString *program);
    // The same, run as root through sudo (see sudoScript()): the password
    // is the first line of stdin, then a marker line, then the agent.
    static QStringList elevatedCommand(const QString &host, QString *program);
    static QString sudoScript();
    static QString loader();
    static constexpr const char *AgentMarker = "#AUSPEX-AGENT";

    bool elevated() const { return !m_secret.isEmpty() && !m_elevating; }
    bool elevating() const { return m_elevating; }
    QString elevationError() const { return m_elevationError; }
    // Restarts the agent as root through sudo; if sudo refuses, it goes back
    // to watching as the user and elevationError says why. The password is kept in memory for
    // reconnects and never written anywhere.
    Q_INVOKABLE void elevate(const QString &password);
    Q_INVOKABLE void dropElevation();
    static bool isLocal(const QString &host);
    static QByteArray agentScript();

    // Public so tests can feed lines without a process; `now` (ms since the
    // epoch) defaults to the clock.
    void handleLine(const QByteArray &line, qint64 now = -1);

    Q_INVOKABLE void start();
    Q_INVOKABLE void stop();
    Q_INVOKABLE void reconnect();

signals:
    void statusChanged();
    void pausedChanged();
    void helloChanged();
    void sampleChanged();
    // Every sample as it arrives, paused or not, for the history store.
    void sampleReceived(const QVariantMap &sample);
    void elevationChanged();
    void activeEpisodesChanged();
    void recentEpisodesChanged();
    // Once per episode, when it ends.
    void episodeClosed(const QVariantMap &episode);

private:
    friend class AuspexTests;
    struct Episode {
        QString kind, category, severity, reason, top, lastTop;
        qint64 start = 0, lastSeen = 0;
        int bursts = 1;
        bool quiet = false;  // not seen since lastSeen
        double value = qQNaN(), peakCpuTemp = qQNaN(), peakGpuTemp = qQNaN(), peakWatts = qQNaN();
    };
    struct Condition {
        QString kind, category, severity, reason;
        double value;
    };
    QVariantMap episodeMap(const Episode &e, bool active) const;
    // Opens, extends and closes episodes from one sample (or none: a status
    // change) at `now`, ms since the epoch.
    void updateEpisodes(const QVariantMap *sample, qint64 now);
    void closeEpisodes(bool keepLink);
    void finish(Episode e);
    static bool brief(const Episode &e);
    QList<Condition> conditions(const QVariantMap &sample) const;
    bool hasEpisode(const QString &kind, const QString &reason) const;

    void setStatus(const QString &status, const QString &error = {}, qint64 now = -1);
    void readOutput();
    void processEnded();
    void checkStale();
    static void push(QList<double> &history, double value);
    static QVariantList toList(const QList<double> &history);

    void wipeSecret();
    QByteArray m_secret;
    bool m_elevating = false;
    QString m_elevationError;
    QString m_name;
    QString m_status = "idle";
    QString m_error;
    bool m_paused = false;
    bool m_stopping = false;
    QProcess m_process;
    QByteArray m_buffer;
    QByteArray m_stderr;
    QTimer m_retry;
    QTimer m_staleCheck;
    int m_retryDelay = 2;
    QVariantMap m_hello;
    QVariantMap m_sample;
    qint64 m_lastUpdate = 0;
    QList<double> m_cpu, m_gpu, m_gpuMemory, m_power, m_npu;
    QHash<QString, QList<double>> m_series;
    QList<QList<double>> m_threads, m_threadsKernel;
    int m_sampleCount = 0;
    QList<QVariant> m_throttles;
    QList<Episode> m_active;
    QVariantList m_recent;
    bool m_linkDown = false;
    qint64 m_peaksShown = 0;
    bool m_peaksDirty = false;
};

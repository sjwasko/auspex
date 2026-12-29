#pragma once

#include <QLockFile>
#include <QObject>
#include <QSqlDatabase>
#include <QStringList>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>

#include <memory>

// A year of GPU history on disk, one SQLite file in ~/.local/share/auspex.
// Every sample lands in a per-second table kept for a day; each finished
// minute is averaged into a table kept for 30 days, and every ten minutes
// into one kept for 365 days. Older rows roll off.
//
// Only one auspex process writes at a time (the window, or `auspex record`
// running as a service); the others take the lock when it frees up and read
// in the meantime, which SQLite's WAL mode allows.
//
// The file carries its schema version (PRAGMA user_version). A file from an
// older auspex gains the newer columns and tables in place when it is opened,
// and the older auspex can still write to it: its INSERTs name their columns.
class HistoryStore : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool recording READ recording NOTIFY recordingChanged)
    Q_PROPERTY(QString path READ path CONSTANT)
    Q_PROPERTY(QString error READ error NOTIFY recordingChanged)
    // Bumped after each write, so the history page can refresh.
    Q_PROPERTY(int revision READ revision NOTIFY revisionChanged)

public:
    // The metrics kept for every GPU, in column order.
    static const QStringList &metrics();
    // Rollup tables also keep the peak of these.
    static const QStringList &peaks();

    static constexpr qint64 RawKeep = 86400;
    static constexpr qint64 MinuteKeep = 30 * 86400;
    static constexpr qint64 TenMinuteKeep = 365 * 86400;
    static constexpr qint64 EpisodeKeep = 365 * 86400;
    static constexpr int ReportKeep = 200;
    // 0: auspex 0.0.x. 1: cpu_temp, thermal and throttle_mask columns,
    // per-reason throttle seconds (thr_m1, thr_m10), episodes, reports.
    // 2: tokens read and written, and the seconds spent on each.
    static constexpr int SchemaVersion = 2;

    explicit HistoryStore(const QString &directory, QObject *parent = nullptr);
    ~HistoryStore() override;

    bool recording() const { return m_recording; }
    QString path() const { return m_path; }
    QString error() const { return m_error; }
    int revision() const { return m_revision; }
    bool isOpen() const { return m_db.isValid() && m_db.isOpen(); }

    // Queues one sample from a host's agent; written within a few seconds.
    void record(const QString &host, const QVariantMap &hello, const QVariantMap &sample, qint64 time);
    // Writes queued samples, then rolls up and prunes when it's due. `now`
    // is seconds since the epoch; tests pass their own.
    void flush(qint64 now = -1);
    void rollup(qint64 now);
    // Queues a closed alert episode (HostConnection's map); written with the
    // samples by whichever auspex holds the lock.
    void recordEpisode(const QVariantMap &episode);

    // Every GPU with history: [{id, host, name, vendor, first, last}].
    Q_INVOKABLE QVariantList gpus() const;
    Q_INVOKABLE int gpuFor(const QString &host) const;
    // About `points` evenly spaced buckets between from and to (seconds),
    // from the finest table that covers the range: {from, step, tier,
    // series: {busy: [...], busy_max: [...], ...}, top: [names]}; read_tps
    // and write_tps are speeds while a model worked, not over idle time. Missing
    // buckets are NaN.
    Q_INVOKABLE QVariantMap query(int gpu, double from, double to, int points) const;
    // Totals for a range: time recorded, average and peak busy, energy, time
    // throttled (throttled_s, thermal_seconds, and throttled_by_reason:
    // [{reason, seconds}], most first), and the processes that topped the GPU
    // most often.
    Q_INVOKABLE QVariantMap summary(int gpu, double from, double to) const;
    // The throttle reasons in a throttle_mask value from query()'s series.
    Q_INVOKABLE QStringList throttleReasons(double mask) const;
    // Closed episodes that overlap from..to (seconds since the epoch, like
    // query()), for one host or all (""), newest first. Each is the map
    // HostConnection makes; start and end are in ms.
    Q_INVOKABLE QVariantList episodes(const QString &host, double from, double to) const;
    // Saved AI reports, keyed by episode; the newest ReportKeep are kept.
    // Saved at once, whichever auspex holds the lock: they are rare and asked for.
    Q_INVOKABLE QString report(const QString &key) const;
    Q_INVOKABLE void saveReport(const QString &key, const QString &json);
    // Writes the range at the table's own resolution; returns an error or "".
    Q_INVOKABLE QString exportCsv(int gpu, double from, double to, const QString &file) const;
    QByteArray csv(int gpu, double from, double to) const;
    // Where the window saves exports: the XDG download folder.
    Q_INVOKABLE QString exportPath(int gpu, double from, double to) const;

    // The table for a range starting at `from`, and its step in seconds.
    static QString tierFor(double from, double to, qint64 now, int *step);

signals:
    void recordingChanged();
    void revisionChanged();

private:
    struct Row {
        int gpu;
        qint64 t;
        QVector<double> values;
        QString top;
        double topGpu;
        qint64 mask;  // -1: the host doesn't say
    };

    bool openDatabase();
    bool migrate();
    void tryLock();
    int gpuId(const QString &host, const QVariantMap &hello);
    QSqlDatabase m_db;
    QString m_path;
    QString m_error;
    QString m_connection;
    std::unique_ptr<QLockFile> m_lock;
    bool m_recording = false;
    int m_revision = 0;
    bool m_ready = false;  // schema is current
    QVector<Row> m_pending;
    QVector<QVariantMap> m_episodes;
    QHash<QString, int> m_gpuIds;
    qint64 m_lastRollup = 0;
    qint64 m_lastPrune = 0;
    QTimer m_flush;
    QTimer m_relock;
};

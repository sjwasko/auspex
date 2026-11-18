#include "historystore.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSqlError>
#include <QSqlQuery>
#include <QStandardPaths>
#include <QUuid>

#include <cmath>

const QStringList &HistoryStore::metrics() {
    static const QStringList list = {"busy", "mhz", "temp", "power", "gfx_power", "mem_gib", "bandwidth",
                                     "dram_gbs", "media", "enc", "dec", "cpu", "throttled", "held"};
    return list;
}

const QStringList &HistoryStore::peaks() {
    static const QStringList list = {"busy", "temp", "power", "bandwidth"};
    return list;
}

HistoryStore::HistoryStore(const QString &directory, QObject *parent)
    : QObject(parent), m_path(directory + "/history.db") {
    // A year of host and process names is nobody else's business: the
    // folder is yours alone, and the database (SQLite gives its -wal and
    // -shm files the same mode) is created private before SQLite opens it.
    QDir().mkpath(directory);
    QFile::setPermissions(directory, QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner);
    {
        QFile db(m_path);
        if (!db.exists() && db.open(QIODevice::WriteOnly))
            db.close();
        db.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    }
    m_lock = std::make_unique<QLockFile>(directory + "/record.lock");
    // No time limit: a lock is taken over only when the auspex that holds
    // it is gone (QLockFile checks its PID), never while it's still running.
    m_lock->setStaleLockTime(0);
    openDatabase();
    tryLock();

    m_flush.setInterval(5000);
    connect(&m_flush, &QTimer::timeout, this, [this] { flush(); });
    m_flush.start();
    // Whoever holds the lock writes; the rest check now and then whether
    // it's free, so closing the window hands over to the service and back.
    m_relock.setInterval(30000);
    connect(&m_relock, &QTimer::timeout, this, &HistoryStore::tryLock);
    m_relock.start();
}

HistoryStore::~HistoryStore() {
    flush();
    if (m_lock && m_recording)
        m_lock->unlock();
    const QString name = m_connection;
    m_db = QSqlDatabase();
    if (!name.isEmpty())
        QSqlDatabase::removeDatabase(name);
}

bool HistoryStore::openDatabase() {
    m_connection = "history-" + QUuid::createUuid().toString(QUuid::WithoutBraces);
    m_db = QSqlDatabase::addDatabase("QSQLITE", m_connection);
    m_db.setDatabaseName(m_path);
    m_db.setConnectOptions("QSQLITE_BUSY_TIMEOUT=3000");
    if (!m_db.open()) {
        m_error = tr("Can't open the history file: %1").arg(m_db.lastError().text());
        return false;
    }
    QSqlQuery q(m_db);
    q.exec("PRAGMA journal_mode=WAL");
    q.exec("PRAGMA synchronous=NORMAL");
    q.exec("CREATE TABLE IF NOT EXISTS gpus (id INTEGER PRIMARY KEY, host TEXT NOT NULL, key TEXT NOT NULL, "
           "name TEXT, vendor TEXT, UNIQUE(host, key))");
    QStringList columns;
    for (const QString &m : metrics())
        columns << m + " REAL";
    const QString raw = columns.join(", ");
    QStringList rolled = columns;
    for (const QString &m : peaks())
        rolled << m + "_max REAL";
    q.exec("CREATE TABLE IF NOT EXISTS s1 (gpu INTEGER, t INTEGER, " + raw + ", top_proc TEXT, top_gpu REAL, "
           "PRIMARY KEY (gpu, t)) WITHOUT ROWID");
    for (const QString &table : {QStringLiteral("m1"), QStringLiteral("m10")})
        q.exec("CREATE TABLE IF NOT EXISTS " + table + " (gpu INTEGER, t INTEGER, " + rolled.join(", ") +
               ", n INTEGER, top_proc TEXT, PRIMARY KEY (gpu, t)) WITHOUT ROWID");
    return true;
}

void HistoryStore::tryLock() {
    if (m_recording || !isOpen())
        return;
    if (m_lock->tryLock(0)) {
        m_recording = true;
        emit recordingChanged();
    }
}

int HistoryStore::gpuId(const QString &host, const QVariantMap &hello) {
    const QVariantMap gpu = hello.value("gpu").toMap();
    const QString name = gpu.value("name").toString().isEmpty() ? hello.value("gpu_name").toString() : gpu.value("name").toString();
    const QString vendor = gpu.value("vendor").toString();
    // One GPU per host today; the key leaves room for a second one.
    const QString key = vendor + ":0";
    const QString cacheKey = host + "\n" + key;
    if (m_gpuIds.contains(cacheKey))
        return m_gpuIds.value(cacheKey);
    QSqlQuery q(m_db);
    q.prepare("INSERT INTO gpus (host, key, name, vendor) VALUES (?, ?, ?, ?) "
              "ON CONFLICT(host, key) DO UPDATE SET name = excluded.name");
    q.addBindValue(host);
    q.addBindValue(key);
    q.addBindValue(name);
    q.addBindValue(vendor);
    q.exec();
    q.prepare("SELECT id FROM gpus WHERE host = ? AND key = ?");
    q.addBindValue(host);
    q.addBindValue(key);
    const int id = q.exec() && q.next() ? q.value(0).toInt() : -1;
    if (id >= 0)
        m_gpuIds.insert(cacheKey, id);
    return id;
}

static double number(const QVariant &v) {
    return v.isValid() && !v.isNull() ? v.toDouble() : qQNaN();
}

void HistoryStore::record(const QString &host, const QVariantMap &hello, const QVariantMap &sample, qint64 time) {
    if (!m_recording || !hello.contains("gpu") || hello.value("gpu").isNull())
        return;
    const int id = gpuId(host, hello);
    if (id < 0)
        return;
    const QVariantMap gpu = sample.value("gpu").toMap();
    const QVariantMap memory = sample.value("memory").toMap();
    const QVariantMap cpu = sample.value("cpu").toMap();
    const bool unified = hello.value("gpu").toMap().value("unified").toBool();

    auto first = [&](const char *a, const char *b) { return gpu.value(a).isNull() || !gpu.contains(a) ? number(gpu.value(b)) : number(gpu.value(a)); };
    double mem = qQNaN();
    if (!memory.value("vram_used").isNull() || !memory.value("gtt_used").isNull())
        mem = ((unified ? memory.value("gtt_used").toDouble() : 0) + memory.value("vram_used").toDouble()) / 1073741824.0;
    double dram = qQNaN();
    if (!gpu.value("dram_read_mbs").isNull() && gpu.contains("dram_read_mbs"))
        dram = (gpu.value("dram_read_mbs").toDouble() + gpu.value("dram_write_mbs").toDouble()) / 1000.0;
    double held = qQNaN();
    if (gpu.value("held_pct").isValid() && !gpu.value("held_pct").isNull()) {
        held = 0;
        const QVariantMap h = gpu.value("held_pct").toMap();
        for (const QVariant &v : h)
            held += v.toDouble();
        held = qMin(100.0, held);
    }
    const QVariant throttling = sample.value("throttling");

    Row row;
    row.gpu = id;
    row.t = time;
    row.values = {number(gpu.value("busy")), number(gpu.value("mhz")), number(gpu.value("temp_c")),
                  first("power_w", "socket_w"), number(gpu.value("gfx_w")), mem, first("dram_pct", "mem_busy"),
                  dram, number(gpu.value("media")), number(gpu.value("enc")), number(gpu.value("dec")),
                  number(cpu.value("util")),
                  throttling.isNull() || !throttling.isValid() ? qQNaN() : (throttling.toList().isEmpty() ? 0.0 : 1.0),
                  held};
    // The process doing the most GPU work, so a spike can be traced to a job.
    row.topGpu = -1;
    for (const QVariant &p : sample.value("processes").toList()) {
        const QVariantMap proc = p.toMap();
        const double score = proc.value("gpu").toDouble() * 1e12 + proc.value("gpu_mem").toDouble();
        if (score > 0 && score > row.topGpu) {
            row.topGpu = score;
            row.top = proc.value("name").toString();
        }
    }
    row.topGpu = row.topGpu < 0 ? qQNaN() : row.topGpu;
    m_pending.append(row);
}

void HistoryStore::flush(qint64 now) {
    if (!isOpen())
        return;
    if (now < 0)
        now = QDateTime::currentSecsSinceEpoch();
    if (!m_pending.isEmpty() && m_recording) {
        m_db.transaction();
        QSqlQuery q(m_db);
        QStringList marks;
        for (int i = 0; i < metrics().size() + 4; ++i)
            marks << "?";
        q.prepare("INSERT OR REPLACE INTO s1 (gpu, t, " + metrics().join(", ") + ", top_proc, top_gpu) VALUES (" + marks.join(", ") + ")");
        for (const Row &row : std::as_const(m_pending)) {
            q.addBindValue(row.gpu);
            q.addBindValue(row.t);
            for (double v : row.values)
                q.addBindValue(std::isnan(v) ? QVariant() : QVariant(v));
            q.addBindValue(row.top.isEmpty() ? QVariant() : QVariant(row.top));
            q.addBindValue(std::isnan(row.topGpu) ? QVariant() : QVariant(row.topGpu));
            q.exec();
        }
        m_db.commit();
        m_pending.clear();
        ++m_revision;
        emit revisionChanged();
    }
    m_pending.clear();
    if (m_recording && now - m_lastRollup >= 60)
        rollup(now);
}

// Averages finished minutes into m1 and finished ten-minute spans into m10,
// then drops rows past each table's keep. Recent spans are redone each time,
// so samples that arrived late are counted.
void HistoryStore::rollup(qint64 now) {
    if (!isOpen())
        return;
    QSqlQuery q(m_db);
    const QStringList &m = metrics();
    m_db.transaction();

    auto build = [&](const QString &from, const QString &to, int step, bool fromRaw, qint64 start, qint64 end) {
        QStringList select;
        for (const QString &c : m)
            select << (fromRaw ? QString("avg(%1)").arg(c)
                               : QString("sum(%1 * n) / sum(CASE WHEN %1 IS NULL THEN 0 ELSE n END)").arg(c));
        for (const QString &c : peaks())
            select << (fromRaw ? QString("max(%1)").arg(c) : QString("max(%1_max)").arg(c));
        select << (fromRaw ? QString("count(*)") : QString("sum(n)"));
        // The process that topped the bucket's busiest moment.
        const QString rank = fromRaw ? "top_gpu" : "busy_max";
        select << QString("(SELECT x.top_proc FROM %1 x WHERE x.gpu = %1.gpu AND x.t >= (%1.t / %2) * %2 AND x.t < (%1.t / %2) * %2 + %2 "
                          "AND x.top_proc IS NOT NULL ORDER BY x.%3 DESC LIMIT 1)").arg(from).arg(step).arg(rank);
        QStringList columns = m;
        for (const QString &c : peaks())
            columns << c + "_max";
        q.prepare(QString("INSERT OR REPLACE INTO %1 (gpu, t, %2, n, top_proc) SELECT gpu, (t / %3) * %3, %4 FROM %5 "
                          "WHERE t >= ? AND t < ? GROUP BY gpu, t / %3")
                      .arg(to, columns.join(", ")).arg(step).arg(select.join(", "), from));
        q.addBindValue(start);
        q.addBindValue(end);
        q.exec();
    };

    // The first rollup after a start catches up on everything still raw.
    const qint64 minuteEnd = now / 60 * 60;
    const qint64 minuteStart = m_lastRollup ? m_lastRollup / 60 * 60 - 120 : minuteEnd - RawKeep;
    build("s1", "m1", 60, true, minuteStart, minuteEnd);
    const qint64 tenEnd = now / 600 * 600;
    const qint64 tenStart = m_lastRollup ? m_lastRollup / 600 * 600 - 1200 : tenEnd - MinuteKeep;
    build("m1", "m10", 600, false, tenStart, tenEnd);

    if (now - m_lastPrune >= 3600 || !m_lastPrune) {
        for (auto [table, keep] : {std::pair<const char *, qint64>{"s1", RawKeep}, {"m1", MinuteKeep}, {"m10", TenMinuteKeep}}) {
            q.prepare(QString("DELETE FROM %1 WHERE t < ?").arg(table));
            q.addBindValue(now - keep);
            q.exec();
        }
        m_lastPrune = now;
    }
    m_db.commit();
    m_lastRollup = now;
}

QVariantList HistoryStore::gpus() const {
    QVariantList list;
    if (!isOpen())
        return list;
    QSqlQuery q(m_db);
    q.exec("SELECT id, host, name, vendor, "
           "(SELECT min(t) FROM m10 WHERE gpu = gpus.id), (SELECT min(t) FROM m1 WHERE gpu = gpus.id), "
           "(SELECT min(t) FROM s1 WHERE gpu = gpus.id), (SELECT max(t) FROM s1 WHERE gpu = gpus.id) FROM gpus ORDER BY host");
    while (q.next()) {
        qint64 first = 0;
        for (int i = 4; i <= 6; ++i)
            if (!q.value(i).isNull() && (!first || q.value(i).toLongLong() < first))
                first = q.value(i).toLongLong();
        if (!first)
            continue;
        list.append(QVariantMap{{"id", q.value(0)}, {"host", q.value(1)}, {"name", q.value(2)}, {"vendor", q.value(3)},
                                {"first", first}, {"last", q.value(7)}});
    }
    return list;
}

int HistoryStore::gpuFor(const QString &host) const {
    for (const QVariant &g : gpus())
        if (g.toMap().value("host").toString() == host)
            return g.toMap().value("id").toInt();
    return -1;
}

QString HistoryStore::tierFor(double from, double to, qint64 now, int *step) {
    Q_UNUSED(to);
    if (from >= now - RawKeep) {
        *step = 1;
        return "s1";
    }
    if (from >= now - MinuteKeep) {
        *step = 60;
        return "m1";
    }
    *step = 600;
    return "m10";
}

// The SELECT list for one bucket: each metric's average and each peak's
// maximum, whichever table they come from.
static QString bucketColumns(bool raw) {
    QStringList select;
    for (const QString &c : HistoryStore::metrics())
        select << (raw ? QString("avg(%1)").arg(c) : QString("sum(%1 * n) / sum(CASE WHEN %1 IS NULL THEN 0 ELSE n END)").arg(c));
    for (const QString &c : HistoryStore::peaks())
        select << (raw ? QString("max(%1)").arg(c) : QString("max(%1_max)").arg(c));
    select << (raw ? QString("count(*)") : QString("sum(n)"));
    return select.join(", ");
}

QVariantMap HistoryStore::query(int gpu, double from, double to, int points) const {
    QVariantMap out;
    if (!isOpen() || to <= from || points < 2)
        return out;
    int tierStep = 1;
    const QString table = tierFor(from, to, QDateTime::currentSecsSinceEpoch(), &tierStep);
    const qint64 span = qint64(to - from);
    qint64 step = qMax<qint64>(tierStep, qint64(std::ceil(double(span) / points / tierStep)) * tierStep);
    const qint64 start = qint64(from) / step * step;
    const int count = int((qint64(to) - start) / step) + 1;
    const bool raw = table == "s1";

    QSqlQuery q(m_db);
    q.prepare(QString("SELECT (o.t / %1) * %1 AS b, %2, "
                      "(SELECT x.top_proc FROM %3 x WHERE x.gpu = ? AND x.t >= (o.t / %1) * %1 AND x.t < (o.t / %1) * %1 + %1 "
                      "AND x.top_proc IS NOT NULL GROUP BY x.top_proc ORDER BY count(*) DESC LIMIT 1) "
                      "FROM %3 o WHERE o.gpu = ? AND o.t >= ? AND o.t <= ? GROUP BY b ORDER BY b")
                  .arg(step).arg(bucketColumns(raw), table));
    q.addBindValue(gpu);
    q.addBindValue(gpu);
    q.addBindValue(start);
    q.addBindValue(qint64(to));
    q.exec();

    const QStringList &m = metrics();
    QStringList names = m;
    for (const QString &c : peaks())
        names << c + "_max";
    QVector<QVariantList> series(names.size());
    for (auto &s : series)
        for (int i = 0; i < count; ++i)
            s.append(qQNaN());
    QVariantList top;
    for (int i = 0; i < count; ++i)
        top.append(QString());
    while (q.next()) {
        const int index = int((q.value(0).toLongLong() - start) / step);
        if (index < 0 || index >= count)
            continue;
        for (int c = 0; c < names.size(); ++c)
            if (!q.value(1 + c).isNull())
                series[c][index] = q.value(1 + c).toDouble();
        top[index] = q.value(names.size() + 2).toString();
    }
    QVariantMap map;
    for (int c = 0; c < names.size(); ++c)
        map.insert(names.at(c), series.at(c));
    out.insert("from", double(start));
    out.insert("step", double(step));
    out.insert("count", count);
    out.insert("tier", table);
    out.insert("series", map);
    out.insert("top", top);
    return out;
}

QVariantMap HistoryStore::summary(int gpu, double from, double to) const {
    QVariantMap out;
    if (!isOpen())
        return out;
    int step = 1;
    const QString table = tierFor(from, to, QDateTime::currentSecsSinceEpoch(), &step);
    const bool raw = table == "s1";
    const QString n = raw ? "1" : "n";
    QSqlQuery q(m_db);
    // Energy counts each recorded second at the average power over it.
    q.prepare(QString("SELECT sum(%1), sum(busy * %1) / sum(CASE WHEN busy IS NULL THEN 0 ELSE %1 END), max(%2), "
                      "sum(power * %1) / sum(CASE WHEN power IS NULL THEN 0 ELSE %1 END), max(%3), sum(power * %1), "
                      "max(%4), sum(throttled * %1), sum(bandwidth * %1) / sum(CASE WHEN bandwidth IS NULL THEN 0 ELSE %1 END), max(%5), "
                      "max(mem_gib) FROM %6 WHERE gpu = ? AND t >= ? AND t <= ?")
                  .arg(n, raw ? "busy" : "busy_max", raw ? "power" : "power_max", raw ? "temp" : "temp_max",
                       raw ? "bandwidth" : "bandwidth_max", table));
    q.addBindValue(gpu);
    q.addBindValue(qint64(from));
    q.addBindValue(qint64(to));
    if (q.exec() && q.next()) {
        const QStringList keys = {"seconds", "busy_avg", "busy_max", "power_avg", "power_max", "energy_j",
                                  "temp_max", "throttled_s", "bandwidth_avg", "bandwidth_max", "mem_max"};
        for (int i = 0; i < keys.size(); ++i)
            out.insert(keys.at(i), q.value(i).isNull() ? QVariant() : QVariant(q.value(i).toDouble()));
    }
    // What was running: the processes that topped the GPU most often.
    q.prepare(QString("SELECT top_proc, sum(%1) AS s FROM %2 WHERE gpu = ? AND t >= ? AND t <= ? AND top_proc IS NOT NULL "
                      "GROUP BY top_proc ORDER BY s DESC LIMIT 6").arg(n, table));
    q.addBindValue(gpu);
    q.addBindValue(qint64(from));
    q.addBindValue(qint64(to));
    QVariantList top;
    if (q.exec())
        while (q.next())
            top.append(QVariantMap{{"name", q.value(0)}, {"seconds", q.value(1).toDouble()}});
    out.insert("top", top);
    out.insert("tier", table);
    out.insert("step", step);
    return out;
}

QByteArray HistoryStore::csv(int gpu, double from, double to) const {
    QByteArray data;
    if (!isOpen())
        return data;
    int step = 1;
    const QString table = tierFor(from, to, QDateTime::currentSecsSinceEpoch(), &step);
    const bool raw = table == "s1";
    QStringList columns = metrics();
    if (!raw)
        for (const QString &c : peaks())
            columns << c + "_max";
    QSqlQuery q(m_db);
    q.prepare(QString("SELECT t, %1, top_proc FROM %2 WHERE gpu = ? AND t >= ? AND t <= ? ORDER BY t").arg(columns.join(", "), table));
    q.addBindValue(gpu);
    q.addBindValue(qint64(from));
    q.addBindValue(qint64(to));
    data += "time," + columns.join(",").toUtf8() + ",top_process\n";
    if (!q.exec())
        return data;
    while (q.next()) {
        QStringList cells = {QDateTime::fromSecsSinceEpoch(q.value(0).toLongLong()).toString(Qt::ISODate)};
        for (int i = 0; i < columns.size(); ++i)
            cells << (q.value(1 + i).isNull() ? QString() : QString::number(q.value(1 + i).toDouble(), 'g', 6));
        QString proc = q.value(columns.size() + 1).toString();
        proc.removeIf([](QChar c) { return c.category() == QChar::Other_Control; });
        // Process names come from other people's machines. A spreadsheet
        // runs a cell starting with = + - or @ as a formula, so those are
        // prefixed with ' to stay text.
        if (!proc.isEmpty() && QString("=+-@").contains(proc.front()))
            proc.prepend('\'');
        proc.replace('"', "\"\"");
        cells << (proc.isEmpty() ? QString() : "\"" + proc + "\"");
        data += cells.join(',').toUtf8() + "\n";
    }
    return data;
}

QString HistoryStore::exportPath(int gpu, double from, double to) const {
    QString host = "gpu";
    for (const QVariant &g : gpus())
        if (g.toMap().value("id").toInt() == gpu)
            host = g.toMap().value("host").toString();
    host.replace(QRegularExpression("[^A-Za-z0-9._-]"), "_");
    QString dir = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
    if (dir.isEmpty())
        dir = QDir::homePath();
    const QString stamp = QDateTime::fromSecsSinceEpoch(qint64(from)).toString("yyyyMMdd-HHmm") + "-" +
                          QDateTime::fromSecsSinceEpoch(qint64(to)).toString("yyyyMMdd-HHmm");
    // A second export of the same minutes gets its own name rather than
    // replacing the first.
    QString path = dir + "/auspex-" + host + "-" + stamp + ".csv";
    for (int n = 2; QFileInfo::exists(path); ++n)
        path = dir + "/auspex-" + host + "-" + stamp + "-" + QString::number(n) + ".csv";
    return path;
}

QString HistoryStore::exportCsv(int gpu, double from, double to, const QString &file) const {
    QSaveFile out(file);
    if (!out.open(QIODevice::WriteOnly))
        return tr("Can't write %1: %2").arg(file, out.errorString());
    out.write(csv(gpu, from, to));
    if (!out.commit())
        return tr("Can't write %1: %2").arg(file, out.errorString());
    return {};
}

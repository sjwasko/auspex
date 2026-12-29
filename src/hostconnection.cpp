#include "hostconnection.h"

#include "throttle.h"

#include <QDateTime>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSet>

#include <sys/resource.h>
#ifdef Q_OS_LINUX
#include <sys/prctl.h>
#endif

HostConnection::HostConnection(const QString &name, QObject *parent)
    : QObject(parent), m_name(name) {
    m_process.setProcessChannelMode(QProcess::SeparateChannels);
    connect(&m_process, &QProcess::readyReadStandardOutput, this, &HostConnection::readOutput);
    connect(&m_process, &QProcess::readyReadStandardError, this, [this] {
        // Keep only the tail; it is what explains a failure.
        m_stderr += m_process.readAllStandardError();
        if (m_stderr.size() > 4096)
            m_stderr = m_stderr.right(4096);
    });
    connect(&m_process, &QProcess::started, this, [this] {
        // The agent travels on stdin, so the watched machine needs nothing
        // installed: python3 reads the script to EOF, then runs it. As root,
        // the password goes first, as its own line, then a marker line; the
        // pieces are written separately so no extra copy of it is made.
        if (!m_secret.isEmpty()) {
            m_process.write(m_secret);
            m_process.write("\n");
            m_process.write(AgentMarker);
            m_process.write("\n");
        }
        m_process.write(agentScript());
        m_process.closeWriteChannel();
    });
    connect(&m_process, &QProcess::finished, this, &HostConnection::processEnded);
    connect(&m_process, &QProcess::errorOccurred, this, [this](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart)
            processEnded();
    });

    m_retry.setSingleShot(true);
    connect(&m_retry, &QTimer::timeout, this, &HostConnection::start);
    m_staleCheck.setInterval(1000);
    connect(&m_staleCheck, &QTimer::timeout, this, &HostConnection::checkStale);
}

HostConnection::~HostConnection() {
    wipeSecret();
    // Whatever was still going ends now, and reaches the history file.
    closeEpisodes(false);
    stop();
}

bool HostConnection::isLocal(const QString &host) {
    return host == "localhost" || host == "local" || host == "127.0.0.1";
}

static QStringList sshArguments(const QString &host, const QString &remote, bool elevated = false);

QStringList HostConnection::command(const QString &host, QString *program) {
    if (isLocal(host)) {
        // -I keeps Python from importing modules out of the current
        // directory (a json.py beside you would run as you) or from
        // PYTHON* variables and the user site directory.
        *program = "python3";
        return {"-I", "-u", "-"};
    }
    // BatchMode: a password prompt would hang invisibly, so fail instead and
    // show why. ServerAlive notices a dead link within ~30 seconds.
    *program = "ssh";
    return sshArguments(host, "exec python3 -I -u -");
}

static QStringList sshArguments(const QString &host, const QString &remote, bool elevated) {
    // Options given here beat ~/.ssh/config. A watched host gets no agent,
    // X11 or port forwarding, whatever the config says for it.
    QStringList args = {"-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                        "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3",
                        "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
                        "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no"};
    // A password crosses this connection, so the host must be the one in
    // known_hosts, even if the config relaxes that (no, accept-new).
    if (elevated)
        args << "-o" << "StrictHostKeyChecking=yes";
    return args << "--" << host << remote;
}

// Runs as `python3 -c`, so stdin is free for the password. It skips to the
// marker, so the password line is dropped even when sudo didn't need it
// (NOPASSWD), runs the agent in fresh globals and lets go of the input.
QString HostConnection::loader() {
    return QString("import sys;d=sys.stdin.buffer.read();i=d.find(b\\\"%1\\n\\\");"
                   "i>=0 or sys.exit(3);s=d[i:];del d;"
                   "exec(compile(s,\\\"auspex-agent\\\",\\\"exec\\\"),{\\\"__name__\\\":\\\"__main__\\\"})")
        .arg(AgentMarker);
}

// The script /bin/sh runs on the host to watch it as root. The shell reads
// the password line itself and first hands `sudo -v` exactly that line and
// then end of input, so a wrong or changed password costs one failed
// attempt, never three (which can lock an account). Only once it's accepted
// does a second sudo get it again, ahead of the marker and the agent; sudo
// keeps no timestamp across commands without a terminal, so it asks again.
// sudo, python3 and cat are named by absolute path, so the user's PATH on
// the host can't swap in another program, and printf is a shell builtin, so
// the password is never on a command line.
QString HostConnection::sudoScript() {
    return QString("IFS= read -r p || exit 3; "
                   "printf \"%s\\n\" \"$p\" | /usr/bin/sudo -S -k -p \"\" -v || "
                   "{ echo \"auspex: sudo refused\" >&2; exit 3; }; "
                   "{ printf \"%s\\n\" \"$p\"; p=; /bin/cat; } | "
                   "/usr/bin/sudo -S -p \"\" /usr/bin/python3 -I -u -c \"%1\"; exit").arg(loader());
}

QStringList HostConnection::elevatedCommand(const QString &host, QString *program) {
    if (isLocal(host)) {
        *program = "/bin/sh";
        return {"-c", sudoScript()};
    }
    // Wrapped in sh, so the host's login shell (bash, zsh, fish) only passes
    // it on; the script has no single quotes of its own.
    *program = "ssh";
    return sshArguments(host, "exec /bin/sh -c '" + sudoScript() + "'", true);
}

void HostConnection::elevate(const QString &password) {
    if (password.isEmpty() || password.contains('\n') || password.contains('\r')) {
        m_elevationError = tr("Enter the sudo password for this host.");
        emit elevationChanged();
        return;
    }
    // While a password is in memory, no core dump of this process.
    struct rlimit none = {0, 0};
    setrlimit(RLIMIT_CORE, &none);
#ifdef Q_OS_LINUX
    prctl(PR_SET_DUMPABLE, 0, 0, 0, 0);
#endif
    wipeSecret();
    m_secret = password.toUtf8();
    m_elevationError.clear();
    m_elevating = true;
    emit elevationChanged();
    stop();
    m_retryDelay = 2;
    start();
}

void HostConnection::dropElevation() {
    if (m_secret.isEmpty() && !m_elevating)
        return;
    wipeSecret();
    m_elevating = false;
    emit elevationChanged();
    reconnect();
}

void HostConnection::wipeSecret() {
    // Best effort: overwrite the bytes before letting the buffer go.
    m_secret.fill('\0');
    m_secret.clear();
}

QByteArray HostConnection::agentScript() {
    QFile file(":/agent/auspex-agent.py");
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray();
}

void HostConnection::start() {
    if (m_process.state() != QProcess::NotRunning)
        return;
    m_stopping = false;
    m_buffer.clear();
    m_stderr.clear();
    setStatus("connecting");
    QString program;
    const QStringList arguments = m_secret.isEmpty() ? command(m_name, &program) : elevatedCommand(m_name, &program);
    m_process.start(program, arguments);
    m_staleCheck.start();
}

void HostConnection::stop() {
    m_stopping = true;
    m_retry.stop();
    m_staleCheck.stop();
    if (m_process.state() != QProcess::NotRunning) {
        m_process.terminate();
        if (!m_process.waitForFinished(1500))
            m_process.kill();
        m_process.waitForFinished(500);
    }
}

void HostConnection::reconnect() {
    stop();
    m_retryDelay = 2;
    start();
}

void HostConnection::setPaused(bool paused) {
    if (paused == m_paused)
        return;
    m_paused = paused;
    emit pausedChanged();
}

void HostConnection::setStatus(const QString &status, const QString &error, qint64 now) {
    if (status == m_status && error == m_error)
        return;
    if (now < 0)
        now = QDateTime::currentMSecsSinceEpoch();
    const bool wasLive = m_status == "live";
    m_status = status;
    m_error = error;
    if (wasLive && status != "live") {
        // No more samples: what they showed ends where they stopped. A live
        // link that drops is an episode of its own; retries of a host that
        // was already down are not.
        closeEpisodes(true);
        m_linkDown = status == "error" || status == "stale";
    }
    if (status == "idle") {
        m_linkDown = false;
        closeEpisodes(false);
    }
    if (status == "live" && m_linkDown) {
        // Down until now; the episode ends once the link has stayed up.
        m_linkDown = false;
        for (Episode &e : m_active)
            if (e.kind == "link")
                e.lastSeen = now;
    }
    updateEpisodes(nullptr, now);
    emit statusChanged();
}

// The process doing the most GPU work, else the most CPU, with the script
// an interpreter runs: "python3 (train.py)".
static QString topProcess(const QVariantMap &sample) {
    QVariantMap best;
    double score = 0, cpu = -1;
    QVariantMap busiest;
    for (const QVariant &p : sample.value("processes").toList()) {
        const QVariantMap proc = p.toMap();
        const double s = proc.value("gpu").toDouble() * 1e12 + proc.value("gpu_mem").toDouble();
        if (s > score) {
            score = s;
            best = proc;
        }
        if (proc.value("cpu").toDouble() > cpu) {
            cpu = proc.value("cpu").toDouble();
            busiest = proc;
        }
    }
    if (best.isEmpty())
        best = busiest;
    const QString name = best.value("name").toString(), cmd = best.value("cmd").toString();
    return cmd.isEmpty() ? name : QString("%1 (%2)").arg(name, cmd);
}

bool HostConnection::hasEpisode(const QString &kind, const QString &reason) const {
    for (const Episode &e : m_active)
        if (e.kind == kind && (kind == "link" || e.reason == reason))
            return true;
    return false;
}

// What in a sample is worth an alert: the same list the window showed
// before 0.2, with its thresholds.
QList<HostConnection::Condition> HostConnection::conditions(const QVariantMap &sample) const {
    QList<Condition> out;
    const QVariantMap cpu = sample.value("cpu").toMap(), gpu = sample.value("gpu").toMap(),
                      memory = sample.value("memory").toMap();
    for (const QVariant &t : sample.value("throttling").toList().mid(0, 16)) {
        const QString label = t.toString();
        if (label.isEmpty())
            continue;
        // Power limits under load are normal (Strix Halo hits them every
        // second); heat is not.
        const bool hot = Throttle::thermal(label);
        out.append({"throttle", hot ? "thermal" : "power", hot ? "critical" : "info", label, qQNaN()});
    }
    // Heat warnings that don't slow anything down, like a Jetson's hot surface.
    for (const QVariant &w : gpu.value("warnings").toList().mid(0, 16)) {
        const QString text = w.toString();
        const bool hot = text.contains("hot", Qt::CaseInsensitive) || Throttle::thermal(text);
        if (!text.isEmpty())
            out.append({"warning", hot ? "thermal" : "other", "warn", text, qQNaN()});
    }
    // 95 °C opens an episode; it lasts until the part is below 90 °C.
    auto temp = [&](const QString &which, const QVariant &v) {
        const double c = v.isNull() ? qQNaN() : v.toDouble();
        if (c >= 95 || (c >= 90 && hasEpisode("temp", which)))
            out.append({"temp", "thermal", "critical", which, c});
    };
    temp("CPU", cpu.value("temp_c"));
    temp("GPU", gpu.value("temp_c"));
    const double gttTotal = memory.value("gtt_total").toDouble(), total = memory.value("total").toDouble();
    if (gttTotal > 0 && memory.value("gtt_used").toDouble() / gttTotal > 0.9)
        out.append({"gpumem", "memory", "warn", "GTT", memory.value("gtt_used").toDouble() / gttTotal});
    if (total > 0 && !memory.value("available").isNull() && memory.value("available").toDouble() / total < 0.05)
        out.append({"memory", "memory", "critical", "RAM", memory.value("available").toDouble() / total});
    if (memory.value("swap_used").toDouble() > 1073741824.0)
        out.append({"swap", "memory", "warn", "Swap", memory.value("swap_used").toDouble()});
    return out;
}

// Intel laptops touch PL4 for a moment all day long. That is normal, and as
// alerts it buried the rest, so it stays in the throttle history only.
bool HostConnection::brief(const Episode &e) {
    return e.reason == "Power (PL4, peak)" && e.lastSeen - e.start < BriefMs;
}

QVariantMap HostConnection::episodeMap(const Episode &e, bool active) const {
    QVariantMap m{{"key", QString("%1|%2|%3|%4").arg(m_name, e.kind, e.reason).arg(e.start / 1000)},
                  {"host", m_name}, {"kind", e.kind}, {"category", e.category}, {"severity", e.severity},
                  {"reason", e.reason}, {"start", double(e.start)}, {"end", active ? 0.0 : double(e.lastSeen)},
                  {"active", active}, {"bursts", e.bursts}, {"top", e.top}};
    for (auto [key, v] : {std::pair<const char *, double>{"value", e.value}, {"peakCpuTemp", e.peakCpuTemp},
                          {"peakGpuTemp", e.peakGpuTemp}, {"peakWatts", e.peakWatts}})
        if (!std::isnan(v))
            m.insert(key, v);
    return m;
}

QVariantList HostConnection::activeEpisodes() const {
    QVariantList list;
    for (int i = m_active.size() - 1; i >= 0; --i)
        if (!brief(m_active.at(i)))
            list.append(episodeMap(m_active.at(i), true));
    return list;
}

void HostConnection::updateEpisodes(const QVariantMap *sample, qint64 now) {
    QList<Condition> seen = sample ? conditions(*sample) : QList<Condition>();
    if (m_linkDown)
        seen.append({"link", "link", "warn", m_error, qQNaN()});
    const QString top = sample ? topProcess(*sample) : QString();
    bool changed = false;
    QSet<int> touched;
    for (const Condition &c : std::as_const(seen)) {
        int i = 0;
        while (i < m_active.size() && !(m_active.at(i).kind == c.kind && (c.kind == "link" || m_active.at(i).reason == c.reason)))
            ++i;
        if (i == m_active.size()) {
            Episode e;
            e.kind = c.kind;
            e.category = c.category;
            e.severity = c.severity;
            e.reason = c.reason;
            e.value = c.value;
            e.top = e.lastTop = top;
            e.start = e.lastSeen = now;
            m_active.append(e);
            changed = changed || !brief(e);
        } else {
            Episode &e = m_active[i];
            const bool wasBrief = brief(e), burst = e.quiet;
            if (burst) {
                ++e.bursts;
                e.quiet = false;
            }
            e.lastSeen = now;
            changed = changed || (!brief(e) && (burst || wasBrief));
            if (!top.isEmpty())
                e.lastTop = top;
            // The worst value: least memory left, else the highest.
            const double worse = std::isnan(e.value) ? c.value : c.kind == "memory" ? qMin(e.value, c.value) : qMax(e.value, c.value);
            if (!std::isnan(worse) && worse != e.value) {
                e.value = worse;
                m_peaksDirty = true;
            }
        }
        touched.insert(i);
    }
    if (sample) {
        const QVariantMap cpu = sample->value("cpu").toMap(), gpu = sample->value("gpu").toMap();
        auto number = [](const QVariant &v) { return v.isNull() || !v.isValid() ? qQNaN() : v.toDouble(); };
        const double cpuTemp = number(cpu.value("temp_c")), gpuTemp = number(gpu.value("temp_c")),
                     watts = gpu.value("power_w").isNull() || !gpu.contains("power_w") ? number(gpu.value("socket_w")) : number(gpu.value("power_w"));
        auto raise = [this](double &peak, double v) {
            if (!std::isnan(v) && (std::isnan(peak) || v > peak)) {
                peak = v;
                m_peaksDirty = true;
            }
        };
        for (Episode &e : m_active) {
            raise(e.peakCpuTemp, cpuTemp);
            raise(e.peakGpuTemp, gpuTemp);
            raise(e.peakWatts, watts);
        }
    }
    // Quiet for QuietMs: the episode is over. Built into a new list rather
    // than erased from the one being walked.
    QList<Episode> keep, ended;
    for (int i = 0; i < m_active.size(); ++i) {
        Episode e = m_active.at(i);
        if (!touched.contains(i))
            e.quiet = true;
        if (!e.quiet || now - e.lastSeen < QuietMs)
            keep.append(e);
        else if (!brief(e))
            ended.append(e);
    }
    m_active = keep;
    for (const Episode &e : std::as_const(ended))
        finish(e);
    if (!ended.isEmpty())
        emit recentEpisodesChanged();
    changed = changed || !ended.isEmpty();
    // Live peaks alone refresh the list now and then, not every second.
    if (changed || (m_peaksDirty && now - m_peaksShown >= PeakRefreshMs)) {
        m_peaksShown = now;
        m_peaksDirty = false;
        emit activeEpisodesChanged();
    }
}

// Ends an episode where it was last seen, naming what was running then.
void HostConnection::finish(Episode e) {
    if (brief(e))
        return;
    if (!e.lastTop.isEmpty())
        e.top = e.lastTop;
    const QVariantMap map = episodeMap(e, false);
    m_recent.prepend(map);
    while (m_recent.size() > MaxRecentEpisodes)
        m_recent.removeLast();
    emit episodeClosed(map);
}

// Ends every episode, or all but the link's.
void HostConnection::closeEpisodes(bool keepLink) {
    QList<Episode> keep, ended;
    for (const Episode &e : std::as_const(m_active))
        (keepLink && e.kind == "link" ? keep : ended).append(e);
    if (ended.isEmpty())
        return;
    m_active = keep;
    for (const Episode &e : std::as_const(ended))
        finish(e);
    emit recentEpisodesChanged();
    emit activeEpisodesChanged();
}

void HostConnection::readOutput() {
    m_buffer += m_process.readAllStandardOutput();
    // The agent's lines are a few kilobytes. A host that sends megabytes
    // without a newline is broken or hostile, so drop the connection rather
    // than buffer it; the retry starts clean.
    if (m_buffer.size() > MaxLine && m_buffer.indexOf('\n') < 0) {
        m_buffer.clear();
        setStatus("error", tr("The host sent a line longer than 1 MiB; reconnecting."));
        m_process.kill();
        return;
    }
    int newline;
    while ((newline = m_buffer.indexOf('\n')) >= 0) {
        const QByteArray line = m_buffer.left(newline);
        m_buffer.remove(0, newline + 1);
        handleLine(line);
    }
}

QVariant HostConnection::sanitized(const QVariant &value, int depth) {
    if (depth > 8)
        return QVariant();
    switch (value.typeId()) {
    case QMetaType::QString: {
        QString text = value.toString().left(MaxString);
        // Control characters would reach a terminal through `auspex export`
        // and `auspex history`, or a spreadsheet through CSV.
        text.removeIf([](QChar c) { return c.category() == QChar::Other_Control; });
        return text;
    }
    case QMetaType::QVariantList: {
        QVariantList list = value.toList().mid(0, MaxList);
        for (QVariant &item : list)
            item = sanitized(item, depth + 1);
        return list;
    }
    case QMetaType::QVariantMap: {
        QVariantMap map;
        const QVariantMap source = value.toMap();
        for (auto it = source.cbegin(); it != source.cend() && map.size() < MaxList; ++it)
            map.insert(it.key().left(64), sanitized(it.value(), depth + 1));
        return map;
    }
    default:
        return value;
    }
}

void HostConnection::handleLine(const QByteArray &line, qint64 now) {
    if (line.size() > MaxLine)
        return;
    if (now < 0)
        now = QDateTime::currentMSecsSinceEpoch();
    QJsonParseError parseError;
    const QJsonDocument document = QJsonDocument::fromJson(line, &parseError);
    if (parseError.error != QJsonParseError::NoError || !document.isObject())
        return;
    QVariantMap object = sanitized(document.object().toVariantMap()).toMap();
    const QString type = object.value("type").toString();

    if (type == "hello") {
        // The CPU page builds one card per thread.
        const int threads = qBound(0, object.value("threads").toInt(), MaxThreads);
        if (object.contains("threads"))
            object["threads"] = threads;
        // The CPU pages draw one bar per CPU id listed in each group and core,
        // so only ids below the thread count are kept, each group or core
        // at most once: a host can't make the window build millions of bars.
        auto cpuIds = [threads](const QVariant &list) {
            QVariantList out;
            for (const QVariant &id : list.toList()) {
                const int n = id.toInt();
                if (n >= 0 && n < threads && !out.contains(n))
                    out.append(n);
            }
            return out;
        };
        QVariantList groups;
        for (const QVariant &group : object.value("ccds").toList().mid(0, 64))
            groups.append(QVariant(cpuIds(group)));
        object["ccds"] = groups;
        QVariantList cores;
        for (const QVariant &core : object.value("cores").toList().mid(0, threads)) {
            QVariantMap c = core.toMap();
            c["threads"] = cpuIds(c.value("threads"));
            cores.append(c);
        }
        object["cores"] = cores;
        m_hello = object;
        if (m_elevating && object.value("root").toBool()) {
            m_elevating = false;
            emit elevationChanged();
        }
        m_retryDelay = 2;
        emit helloChanged();
        return;
    }
    if (type != "sample")
        return;

    m_lastUpdate = now;
    if (m_status != "live")
        setStatus("live", {}, now);

    // History keeps moving while paused, so resuming shows no gap; only the
    // numbers on screen hold still.
    const QVariantMap cpu = object.value("cpu").toMap();
    const QVariantMap gpu = object.value("gpu").toMap();
    const QVariantMap memory = object.value("memory").toMap();
    const QVariantMap npu = object.value("npu").toMap();
    push(m_cpu, cpu.value("util").toDouble());
    push(m_gpu, gpu.value("busy").toDouble());
    push(m_gpuMemory, (memory.value("gtt_used").toDouble() + memory.value("vram_used").toDouble()) / (1024.0 * 1024 * 1024));
    push(m_power, gpu.value("socket_w").toDouble());
    push(m_npu, npu.value("activity").toDouble());

    auto series = [this](const QString &key, const QVariant &value) {
        // A missing reading is NaN, which the graph leaves as a gap.
        push(m_series[key], value.isNull() || !value.isValid() ? qQNaN() : value.toDouble());
    };
    const QVariantMap split = cpu.value("split").toMap();
    double coresPower = 0;
    for (const QVariant &w : cpu.value("core_w").toList())
        coresPower += w.toDouble();
    series("cpuSystem", split.value("system"));
    series("cpuIowait", split.value("iowait"));
    series("cpuTemp", cpu.value("temp_c"));
    series("coresPower", cpu.value("core_w").toList().isEmpty() ? QVariant() : QVariant(coresPower));
    series("gpuClock", gpu.value("mhz"));
    series("gpuTemp", gpu.value("temp_c"));
    series("gfxPower", gpu.value("gfx_w"));
    series("media", gpu.value("media"));
    series("dramRead", gpu.value("dram_read_mbs"));
    series("dramWrite", gpu.value("dram_write_mbs"));
    series("dramPct", gpu.value("dram_pct"));
    series("memBusy", gpu.value("mem_busy"));
    series("enc", gpu.value("enc"));
    series("renderer", gpu.value("renderer"));
    series("tiler", gpu.value("tiler"));
    series("dec", gpu.value("dec"));
    // Null with no model server on the host; 0 while one sits idle.
    const QVariantMap llm = object.value("llm").toMap();
    series("readTps", llm.value("read_tps"));
    series("writeTps", llm.value("write_tps"));
    series("vramUsed", memory.value("vram_used").isNull() ? QVariant() : QVariant(memory.value("vram_used").toDouble() / (1024.0 * 1024 * 1024)));

    // One history per CPU thread, so a bogus count can't eat memory.
    const QVariantList threads = cpu.value("threads").toList().mid(0, MaxThreads);
    const QVariantList kernel = cpu.value("threads_kernel").toList().mid(0, MaxThreads);
    while (m_threads.size() < threads.size())
        m_threads.append(QList<double>());
    while (m_threadsKernel.size() < kernel.size())
        m_threadsKernel.append(QList<double>());
    for (int i = 0; i < threads.size(); ++i)
        push(m_threads[i], threads.at(i).toDouble());
    for (int i = 0; i < kernel.size(); ++i)
        push(m_threadsKernel[i], kernel.at(i).isNull() ? qQNaN() : kernel.at(i).toDouble());
    series("cpuKernel", split.isEmpty() ? QVariant() : QVariant(split.value("system").toDouble() + split.value("irq").toDouble()));
    ++m_sampleCount;

    // One entry per sample: QList::append(list) would splice in its items.
    m_throttles.append(QVariant(object.value("throttling").toList().mid(0, 16)));
    while (m_throttles.size() > HistoryLength)
        m_throttles.removeFirst();
    updateEpisodes(&object, now);
    if (!m_paused)
        m_sample = object;
    emit sampleChanged();
    emit sampleReceived(object);
}

void HostConnection::processEnded() {
    m_staleCheck.stop();
    if (m_stopping) {
        setStatus("idle");
        return;
    }
    // ssh and python put the useful sentence last.
    QString reason = QString::fromUtf8(m_stderr).trimmed();
    QStringList lines = reason.split('\n', Qt::SkipEmptyParts);
    reason = lines.isEmpty() ? QString() : lines.last().trimmed();
    // As root, a refusal from sudo ends root for this host at once: the
    // password is forgotten and the agent restarts as the user, so a bad
    // password is never tried again. Connection failures keep it and retry.
    if (!m_secret.isEmpty() && (m_stderr.contains("auspex: sudo refused") || m_stderr.contains("sudo:")
                                || m_stderr.contains("sudo-rs:"))) {
        lines.removeIf([](const QString &l) { return l.startsWith("auspex:") || l.trimmed() == "Sorry, try again."; });
        const QString why = lines.isEmpty() ? QString() : lines.last().trimmed();
        m_elevationError = why.isEmpty() || why.contains("incorrect password") || why.contains("Authentication failed")
                               ? tr("sudo on %1 didn't accept that password.").arg(m_name)
                               : tr("sudo on %1 said: %2").arg(m_name, why.left(200));
        wipeSecret();
        m_elevating = false;
        emit elevationChanged();
        m_retryDelay = 2;
        start();
        return;
    }
    if (m_process.error() == QProcess::FailedToStart)
        reason = tr("Could not run %1.").arg(m_process.program());
    else if (reason.isEmpty())
        reason = tr("The connection closed.");
    setStatus("error", reason);
    m_retry.start(m_retryDelay * 1000);
    m_retryDelay = qMin(m_retryDelay * 2, 30);
}

void HostConnection::checkStale() {
    if (m_status == "live" && QDateTime::currentMSecsSinceEpoch() - m_lastUpdate > 5000)
        setStatus("stale", tr("No data for over 5 seconds."));
}

void HostConnection::push(QList<double> &history, double value) {
    history.append(value);
    while (history.size() > HistoryLength)
        history.removeFirst();
}

QVariantMap HostConnection::histories() const {
    QVariantMap map;
    for (auto it = m_series.begin(); it != m_series.end(); ++it)
        map.insert(it.key(), toList(it.value()));
    return map;
}

QVariantList HostConnection::threadHistory() const {
    QVariantList list;
    for (const auto &thread : m_threads)
        list.append(QVariant(toList(thread)));
    return list;
}

QVariantList HostConnection::threadKernelHistory() const {
    QVariantList list;
    for (const auto &thread : m_threadsKernel)
        list.append(QVariant(toList(thread)));
    return list;
}

QVariantList HostConnection::throttleHistory() const {
    return m_throttles;
}

QVariantList HostConnection::toList(const QList<double> &history) {
    QVariantList list;
    list.reserve(history.size());
    for (double v : history)
        list.append(v);
    return list;
}

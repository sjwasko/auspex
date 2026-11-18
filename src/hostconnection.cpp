#include "hostconnection.h"

#include <QDateTime>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>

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

void HostConnection::setStatus(const QString &status, const QString &error) {
    if (status == m_status && error == m_error)
        return;
    m_status = status;
    m_error = error;
    emit statusChanged();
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

void HostConnection::handleLine(const QByteArray &line) {
    if (line.size() > MaxLine)
        return;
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

    m_lastUpdate = QDateTime::currentMSecsSinceEpoch();
    if (m_status != "live")
        setStatus("live");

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

#include "backend.h"

#include "historystore.h"
#include "hostconnection.h"

#include <QDateTime>

#include <algorithm>

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>
#include <QSaveFile>

Backend::Backend(const QStringList &hosts, const QString &configFile, QObject *parent)
    : QObject(parent), m_configFile(configFile) {
    for (const QString &host : hosts)
        adopt(new HostConnection(host, this));
}

void Backend::adopt(HostConnection *host) {
    m_hosts.append(host);
    connect(host, &HostConnection::activeEpisodesChanged, this, &Backend::episodesChanged);
    connect(host, &HostConnection::recentEpisodesChanged, this, &Backend::episodesChanged);
}

QVariantList Backend::episodes() const {
    QVariantList active, recent;
    for (QObject *object : m_hosts) {
        const auto *host = static_cast<HostConnection *>(object);
        active += host->activeEpisodes();
        recent += host->recentEpisodes();
    }
    auto newest = [](const QVariant &a, const QVariant &b) {
        return a.toMap().value("start").toDouble() > b.toMap().value("start").toDouble();
    };
    std::sort(active.begin(), active.end(), newest);
    std::sort(recent.begin(), recent.end(), newest);
    return (active + recent).mid(0, MaxEpisodes);
}

int Backend::activeCount() const {
    int n = 0;
    for (QObject *host : m_hosts)
        n += static_cast<HostConnection *>(host)->activeEpisodes().size();
    return n;
}

void Backend::setCurrentIndex(int index) {
    if (index < 0 || index >= m_hosts.size() || index == m_current)
        return;
    m_current = index;
    emit currentChanged();
}

QStringList Backend::hostNames() const {
    QStringList names;
    for (QObject *host : m_hosts)
        names.append(static_cast<HostConnection *>(host)->name());
    return names;
}

void Backend::setHistory(HistoryStore *store) {
    m_history = store;
    for (QObject *host : m_hosts)
        watch(static_cast<HostConnection *>(host));
}

void Backend::watch(HostConnection *host) {
    if (!m_history)
        return;
    connect(host, &HostConnection::sampleReceived, m_history, [this, host](const QVariantMap &sample) {
        // The viewer's clock, not the agent's: hosts can disagree.
        m_history->record(host->name(), host->hello(), sample, QDateTime::currentSecsSinceEpoch());
    });
    connect(host, &HostConnection::episodeClosed, m_history, &HistoryStore::recordEpisode);
}

void Backend::startAll() {
    m_started = true;
    for (QObject *host : m_hosts)
        static_cast<HostConnection *>(host)->start();
}

// An SSH alias, hostname, IP address, or user@host. Anything else could be
// read by ssh as an option, so it is refused.
bool Backend::validHostName(const QString &name) {
    static const QRegularExpression valid("^[A-Za-z0-9_][A-Za-z0-9._:@%-]*$");
    return valid.match(name).hasMatch();
}

QString Backend::addHost(const QString &raw) {
    const QString name = raw.trimmed();
    if (name.isEmpty())
        return tr("Enter a host name.");
    if (!validHostName(name))
        return tr("Use an SSH alias, a hostname or address, or user@host.");
    const int existing = hostNames().indexOf(name);
    if (existing >= 0) {
        setCurrentIndex(existing);
        return tr("%1 is already on the dashboard.").arg(name);
    }
    auto *host = new HostConnection(name, this);
    adopt(host);
    watch(host);
    emit hostsChanged();
    emit episodesChanged();
    setCurrentIndex(m_hosts.size() - 1);
    if (m_started)
        host->start();
    save();
    return {};
}

void Backend::removeHost(int index) {
    if (index < 0 || index >= m_hosts.size() || m_hosts.size() == 1)
        return;
    QObject *host = m_hosts.takeAt(index);
    static_cast<HostConnection *>(host)->stop();
    // Point at a host that still exists before QML drops the old one.
    if (m_current >= m_hosts.size() || m_current > index)
        m_current = qMax(0, m_current - 1);
    host->disconnect(this);
    emit hostsChanged();
    emit currentChanged();
    emit episodesChanged();
    host->deleteLater();
    save();
}

// Rewrites the hosts file atomically, keeping its comment lines.
void Backend::save() const {
    if (m_configFile.isEmpty())
        return;
    QStringList comments;
    QFile current(m_configFile);
    if (current.open(QIODevice::ReadOnly)) {
        for (const QByteArray &line : current.readAll().split('\n'))
            if (line.trimmed().startsWith('#'))
                comments.append(QString::fromUtf8(line));
    }
    if (comments.isEmpty())
        comments.append("# Hosts auspex watches, one per line.");
    QDir().mkpath(QFileInfo(m_configFile).absolutePath());
    QSaveFile file(m_configFile);
    if (!file.open(QIODevice::WriteOnly))
        return;
    file.write((comments + hostNames()).join('\n').toUtf8() + "\n");
    file.commit();
}

QStringList Backend::hostArguments(const QStringList &arguments) {
    QStringList hosts;
    for (const QString &argument : arguments)
        if (!argument.startsWith('-') && !hosts.contains(argument))
            hosts.append(argument);
    return hosts;
}

QStringList Backend::loadHosts(const QStringList &arguments, const QString &configFile) {
    QStringList hosts = hostArguments(arguments);
    if (!hosts.isEmpty())
        return hosts;

    QFile file(configFile);
    if (file.open(QIODevice::ReadOnly)) {
        for (const QByteArray &raw : file.readAll().split('\n')) {
            const QString line = QString::fromUtf8(raw).section('#', 0, 0).trimmed();
            // The file is plain text anyone with your account can edit;
            // a line ssh would read as an option is skipped like a bad
            // name typed into the window.
            if (!line.isEmpty() && validHostName(line) && !hosts.contains(line))
                hosts.append(line);
        }
    }
    if (hosts.isEmpty())
        hosts.append("localhost");
    return hosts;
}

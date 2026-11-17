#include "backend.h"

#include "hostconnection.h"

#include <QFile>

Backend::Backend(const QStringList &hosts, QObject *parent) : QObject(parent) {
    for (const QString &host : hosts)
        m_hosts.append(new HostConnection(host, this));
}

void Backend::setCurrentIndex(int index) {
    if (index < 0 || index >= m_hosts.size() || index == m_current)
        return;
    m_current = index;
    emit currentChanged();
}

void Backend::startAll() {
    for (QObject *host : m_hosts)
        static_cast<HostConnection *>(host)->start();
}

QStringList Backend::loadHosts(const QStringList &arguments, const QString &configFile) {
    QStringList hosts;
    for (const QString &argument : arguments)
        if (!argument.startsWith('-') && !hosts.contains(argument))
            hosts.append(argument);
    if (!hosts.isEmpty())
        return hosts;

    QFile file(configFile);
    if (file.open(QIODevice::ReadOnly)) {
        for (const QByteArray &raw : file.readAll().split('\n')) {
            const QString line = QString::fromUtf8(raw).section('#', 0, 0).trimmed();
            if (!line.isEmpty() && !hosts.contains(line))
                hosts.append(line);
        }
    }
    if (hosts.isEmpty())
        hosts.append("localhost");
    return hosts;
}

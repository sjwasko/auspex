#pragma once

#include <QObject>
#include <QStringList>

class HostConnection;

// The list of watched machines and which one the window shows.
class Backend : public QObject {
    Q_OBJECT
    Q_PROPERTY(QList<QObject *> hosts READ hosts CONSTANT)
    Q_PROPERTY(int currentIndex READ currentIndex WRITE setCurrentIndex NOTIFY currentChanged)
    Q_PROPERTY(QObject *current READ current NOTIFY currentChanged)

public:
    explicit Backend(const QStringList &hosts, QObject *parent = nullptr);

    QList<QObject *> hosts() const { return m_hosts; }
    int currentIndex() const { return m_current; }
    void setCurrentIndex(int index);
    QObject *current() const { return m_hosts.value(m_current); }

    Q_INVOKABLE void startAll();

    // Hosts named on the command line win; otherwise ~/.config/halo/hosts,
    // one per line; otherwise this machine.
    static QStringList loadHosts(const QStringList &arguments, const QString &configFile);

signals:
    void currentChanged();

private:
    QList<QObject *> m_hosts;
    int m_current = 0;
};

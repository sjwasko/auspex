#pragma once

#include <QObject>
#include <QStringList>
#include <QVariantList>

class HistoryStore;
class HostConnection;

// The list of watched machines and which one the window shows. Hosts added
// or removed in the window are saved to the hosts file, unless the hosts
// came from the command line.
class Backend : public QObject {
    Q_OBJECT
    Q_PROPERTY(QList<QObject *> hosts READ hosts NOTIFY hostsChanged)
    Q_PROPERTY(int currentIndex READ currentIndex WRITE setCurrentIndex NOTIFY currentChanged)
    Q_PROPERTY(QObject *current READ current NOTIFY currentChanged)
    Q_PROPERTY(bool saves READ saves CONSTANT)
    // Every host's alert episodes, active ones first, then the rest newest
    // first (at most MaxEpisodes), and how many are active.
    Q_PROPERTY(QVariantList episodes READ episodes NOTIFY episodesChanged)
    Q_PROPERTY(int activeCount READ activeCount NOTIFY episodesChanged)

public:
    static constexpr int MaxEpisodes = 300;
    // configFile empty: nothing is saved.
    explicit Backend(const QStringList &hosts, const QString &configFile = {}, QObject *parent = nullptr);

    QList<QObject *> hosts() const { return m_hosts; }
    int currentIndex() const { return m_current; }
    void setCurrentIndex(int index);
    QObject *current() const { return m_hosts.value(m_current); }
    bool saves() const { return !m_configFile.isEmpty(); }
    QStringList hostNames() const;
    QVariantList episodes() const;
    int activeCount() const;

    // Hands every host's samples, present and future, to the store.
    void setHistory(HistoryStore *store);

    Q_INVOKABLE void startAll();
    // Returns an empty string on success, or why the name was refused.
    Q_INVOKABLE QString addHost(const QString &name);
    Q_INVOKABLE void removeHost(int index);

    // Hosts named on the command line win; otherwise ~/.config/auspex/hosts,
    // one per line; otherwise this machine.
    static QStringList loadHosts(const QStringList &arguments, const QString &configFile);
    static QStringList hostArguments(const QStringList &arguments);
    static bool validHostName(const QString &name);

signals:
    void hostsChanged();
    void currentChanged();
    void episodesChanged();

private:
    void save() const;
    void watch(HostConnection *host);
    void adopt(HostConnection *host);
    HistoryStore *m_history = nullptr;

    QList<QObject *> m_hosts;
    QString m_configFile;
    int m_current = 0;
    bool m_started = false;
};

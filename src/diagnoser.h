#pragma once

#include <QElapsedTimer>
#include <QObject>
#include <QPointer>
#include <QTimer>
#include <QUrl>
#include <QVariantMap>

class QNetworkAccessManager;
class QNetworkReply;
class QProcess;

// Diagnose an alert episode: facts computed here at once, then a structured
// report from an AI engine (an OpenAI-compatible endpoint, or Claude Code with
// every tool off). Everything from hosts or the model is data: it is escaped
// in HTML and never run.
class Diagnoser : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool available READ available NOTIFY configChanged)
    Q_PROPERTY(QString engineLabel READ engineLabel NOTIFY configChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(QString stage READ stage NOTIFY stateChanged)
    Q_PROPERTY(QString error READ error NOTIFY stateChanged)
    Q_PROPERTY(QVariantMap report READ report NOTIFY stateChanged)

public:
    struct Config {
        QString engine = "openai"; // openai or claude
        QString url;               // OpenAI-compatible base, ending in /v1
        QString model;
        QString keyFile;           // read at call time, never logged
        int timeout = 120;         // seconds
        int maxTokens = 3000;
        bool jsonMode = true;      // send response_format json_object
        bool available = false;
    };
    // ~/.config/auspex/ai.conf, or $AUSPEX_AI_CONF.
    static QString configPath();
    static Config readConfig(const QString &path);

    explicit Diagnoser(QObject *parent = nullptr);
    ~Diagnoser() override;

    bool available() const { return m_config.available; }
    QString engineLabel() const;
    bool busy() const { return m_busy; }
    QString stage() const { return m_stage; }
    QString error() const { return m_error; }
    QVariantMap report() const { return m_report; }

    Q_INVOKABLE void reloadConfig();
    Q_INVOKABLE void diagnose(const QVariantMap &context);
    Q_INVOKABLE void cancel();
    Q_INVOKABLE QString markdown() const { return toMarkdown(m_report); }
    Q_INVOKABLE QString html() const { return toHtml(m_report); }
    Q_INVOKABLE QString saveHtml(const QUrl &file) const;
    Q_INVOKABLE QString suggestedFileName() const { return fileNameFor(m_report); }
    Q_INVOKABLE void copyText(const QString &text) const;
    Q_INVOKABLE void loadCached(const QString &json);

    // The pure parts, public for the tests and the bake-off tool.
    static QVariantList facts(const QVariantMap &context);
    static QString platformFacts(const QVariantMap &host);
    static QString systemPrompt(const QVariantMap &context);
    static QString userPrompt(const QVariantMap &context, const QVariantList &facts);
    static QVariantMap parseReport(const QByteArray &text, QString *error);
    static QString toMarkdown(const QVariantMap &report);
    static QString toHtml(const QVariantMap &report);
    static QString fileNameFor(const QVariantMap &report);

signals:
    void configChanged();
    void stateChanged();
    void reportReady(const QString &key, const QString &json);

private:
    void askOpenAi(const QString &system, const QString &user);
    void askClaude(const QString &system, const QString &user);
    void finish(const QByteArray &answer, const QString &error);
    QByteArray readKey(QString *error) const;

    Config m_config;
    QNetworkAccessManager *m_net = nullptr;
    QPointer<QNetworkReply> m_reply;
    QPointer<QProcess> m_proc;
    QTimer m_deadline;
    QElapsedTimer m_clock;
    bool m_busy = false;
    QString m_stage;
    QString m_error;
    QVariantMap m_report;
};

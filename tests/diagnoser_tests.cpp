#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSignalSpy>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QtTest>

#include "diagnoser.h"

namespace {

void write(const QString &path, const QByteArray &data, bool executable = false)
{
    QFile f(path);
    QVERIFY(f.open(QIODevice::WriteOnly));
    f.write(data);
    f.close();
    if (executable)
        f.setPermissions(f.permissions() | QFileDevice::ExeOwner);
}

const QByteArray Report = R"({"headline":"CPU too hot under a long compile","risk":"high","confidence":"medium",
"summary":"The CPU hit 99 C.","evidence":[{"label":"Peak CPU","value":"99 C","tone":"bad"}],
"root_causes":[{"title":"Cooling","explanation":"Fans at max."}],
"actions":[{"priority":"long_term","title":"Clean fans","impact":"-5 C","rationale":"dust","command":"","tradeoff":"none"},
{"priority":"immediate","title":"Look at sensors","impact":"","rationale":"see","command":"sensors","tradeoff":"none"}],
"verify":["Peak CPU below 95 C"]})";

// A thermal episode with a short window, as the integrator builds it.
QVariantMap context()
{
    const double start = 1796590000000.0;
    QVariantList cpuTemp, power, busy;
    for (int i = 0; i < 30; ++i) {
        cpuTemp << 80 + i % 20;
        power << 60 + i;
        busy << (i % 3 ? QVariant(50) : QVariant());
    }
    return {
        {"episode", QVariantMap{{"key", "box|throttle|Thermal (CPU)|1796590000"}, {"host", "box"}, {"kind", "throttle"},
                                {"category", "thermal"}, {"severity", "warn"}, {"reason", "Thermal (CPU)"},
                                {"start", start}, {"end", start + 134000}, {"active", false}, {"bursts", 37},
                                {"peakCpuTemp", 99.4}, {"peakWatts", 96.2}, {"top", "python3 (train.py)"}}},
        {"host", QVariantMap{{"name", "box"}, {"cpu_model", "AMD RYZEN AI MAX+ 395 w/ Radeon 8060S"},
                             {"gpu", QVariantMap{{"name", "Radeon 8060S"}, {"vendor", "amd"}, {"unified", true}}}}},
        {"live", QVariantMap{{"memory", QVariantMap{{"total", 128.0 * (1 << 30)}, {"available", 64.0 * (1 << 30)},
                                                    {"swap_total", 8.0 * (1 << 30)}, {"swap_used", 2.0 * (1 << 30)}}},
                             {"cpu", QVariantMap{{"temp_c", 97}, {"thread_mhz", QVariantList(32, 3000)}}}}},
        {"processes", QVariantList{QVariantMap{{"pid", 42}, {"name", "python3"}, {"cmd", "train.py"}}}},
        {"window", QVariantMap{{"from", start / 1000 - 10}, {"to", start / 1000 + 280}, {"step", 10},
                               {"series", QVariantMap{{"cpu_temp", cpuTemp}, {"power", power}, {"busy", busy}}}}},
        {"summary", QVariantMap{{"power_avg", 71.5}, {"busy_avg", 50},
                                {"throttled_by_reason", QVariantList{QVariantMap{{"reason", "Thermal (CPU)"}, {"seconds", 120}}}}}},
    };
}

// Answers one HTTP request per connection with a fixed reply, or never.
class FakeEndpoint : public QTcpServer {
public:
    QByteArray status = "200 OK", body, request;
    bool silent = false;

    FakeEndpoint()
    {
        listen(QHostAddress::LocalHost);
        connect(this, &QTcpServer::newConnection, this, [this] {
            QTcpSocket *s = nextPendingConnection();
            connect(s, &QTcpSocket::readyRead, s, [this, s] {
                request += s->readAll();
                const int head = request.indexOf("\r\n\r\n");
                const QRegularExpressionMatch m = QRegularExpression("Content-Length: (\\d+)", QRegularExpression::CaseInsensitiveOption)
                                                      .match(QString::fromLatin1(request));
                if (head < 0 || !m.hasMatch() || request.size() < head + 4 + m.captured(1).toInt() || silent)
                    return;
                s->write("HTTP/1.1 " + status + "\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: " +
                         QByteArray::number(body.size()) + "\r\n\r\n" + body);
                s->disconnectFromHost();
            });
        });
    }
    QByteArray requestBody() const { return request.mid(request.indexOf("\r\n\r\n") + 4); }
};

QByteArray completion(const QString &content, const QString &finish = "stop")
{
    return QJsonDocument(QJsonObject{{"choices", QJsonArray{QJsonObject{
                                                     {"message", QJsonObject{{"role", "assistant"}, {"content", content},
                                                                             {"reasoning_content", "Loading model... {\"headline\":\"wrong\"}"}}},
                                                     {"finish_reason", finish}}}}})
        .toJson();
}

} // namespace

class DiagnoserTests : public QObject {
    Q_OBJECT

    QTemporaryDir dir;
    QString conf() const { return dir.path() + "/ai.conf"; }

    void useEndpoint(const FakeEndpoint &server, int timeout = 30)
    {
        write(dir.path() + "/ai.key", "sekret-key-123\n");
        write(conf(), QString("[ai]\nengine=openai\nurl=http://127.0.0.1:%1/v1/\nmodel=tiny\nkey_file=%2\ntimeout=%3\n")
                          .arg(server.serverPort()).arg(dir.path() + "/ai.key").arg(timeout).toUtf8());
    }

    QVariantMap run(Diagnoser &d)
    {
        d.diagnose(context());
        if (d.busy())
            [&] { QTRY_VERIFY_WITH_TIMEOUT(!d.busy(), 15000); }();
        return d.report();
    }

private slots:
    void initTestCase() { qputenv("AUSPEX_AI_CONF", conf().toUtf8()); }

    void configNeedsUrlAndModelOrClaudeOnPath()
    {
        QVERIFY(!Diagnoser::readConfig(dir.path() + "/missing.conf").available);
        write(conf(), "[ai]\nurl=https://box:9443/v1/\nmodel=flash\nkey_file=~/.config/auspex/ai.key\n");
        Diagnoser::Config c = Diagnoser::readConfig(conf());
        QVERIFY(c.available);
        QCOMPARE(c.engine, QString("openai"));
        QCOMPARE(c.url, QString("https://box:9443/v1"));
        QCOMPARE(c.keyFile, QDir::homePath() + "/.config/auspex/ai.key");
        QCOMPARE(c.timeout, 120);
        QCOMPARE(c.maxTokens, 3000);
        write(conf(), "[ai]\nurl=https://box:9443/v1\n");
        QVERIFY(!Diagnoser::readConfig(conf()).available);

        const QByteArray path = qgetenv("PATH");
        write(conf(), "[ai]\nengine=claude\n");
        qputenv("PATH", dir.path().toUtf8() + "/nothing");
        QVERIFY(!Diagnoser::readConfig(conf()).available);
        QDir(dir.path()).mkpath("bin");
        write(dir.path() + "/bin/claude", "#!/bin/sh\n", true);
        qputenv("PATH", dir.path().toUtf8() + "/bin");
        QVERIFY(Diagnoser::readConfig(conf()).available);
        qputenv("PATH", path);
    }

    void parserFindsTheReportInFencesProseAndThinking()
    {
        QString error;
        QVariantMap r = Diagnoser::parseReport("```json\n" + Report + "\n```", &error);
        QVERIFY(error.isEmpty());
        QCOMPARE(r.value("headline").toString(), QString("CPU too hot under a long compile"));
        // Actions come back ordered immediate first.
        QCOMPARE(r.value("actions").toList().first().toMap().value("command").toString(), QString("sensors"));
        r = Diagnoser::parseReport("<think>maybe {\"headline\": \"no\"}</think>Here you go: " + Report + " Hope that helps {x}.", &error);
        QCOMPARE(r.value("risk").toString(), QString("high"));
        QCOMPARE(r.value("verify").toList().size(), 1);
        r = Diagnoser::parseReport("Some notes {not json} then " + Report, &error);
        QCOMPARE(r.value("summary").toString(), QString("The CPU hit 99 C."));
    }

    void parserNormalisesEnumsAndMissingFields()
    {
        QString error;
        const QVariantMap r = Diagnoser::parseReport(
            R"({"headline":"h","risk":"EXTREME","confidence":"High","evidence":[{"label":"a","value":"b","tone":"purple"},{}],
               "actions":[{"priority":"Short-term","title":"t"},{"priority":"whenever","title":"u"}],"verify":[3,"ok"]})", &error);
        QVERIFY(error.isEmpty());
        QCOMPARE(r.value("risk").toString(), QString("medium"));
        QCOMPARE(r.value("confidence").toString(), QString("high"));
        QCOMPARE(r.value("evidence").toList().size(), 1);
        QCOMPARE(r.value("evidence").toList().first().toMap().value("tone").toString(), QString("info"));
        QCOMPARE(r.value("actions").toList().at(0).toMap().value("priority").toString(), QString("short_term"));
        QCOMPARE(r.value("actions").toList().at(1).toMap().value("priority").toString(), QString("short_term"));
        QCOMPARE(r.value("root_causes").toList().size(), 0);
        QCOMPARE(r.value("verify").toList(), QVariantList{"ok"});
        QCOMPARE(r.value("summary").toString(), QString());
    }

    void parserRejectsGarbage()
    {
        for (const QByteArray &bad : {QByteArray(), QByteArray("I could not do that."), QByteArray("{\"headline\": \"unterminated"),
                                      QByteArray("{\"foo\": 1}"), QByteArray("[1,2,3]")}) {
            QString error;
            QVERIFY(Diagnoser::parseReport(bad, &error).isEmpty());
            QVERIFY2(!error.isEmpty(), bad.constData());
        }
    }

    void factsComeFromTheContextAlone()
    {
        QStringList lines;
        for (const QVariant &f : Diagnoser::facts(context()))
            lines << f.toMap().value("label").toString() + "=" + f.toMap().value("value").toString();
        const QString all = lines.join("\n");
        QVERIFY2(all.contains("Length=2m 14s"), qPrintable(all));
        QVERIFY(all.contains("Bursts=37"));
        QVERIFY(all.contains("Throttled: Thermal (CPU)=2m 0s"));
        QVERIFY(all.contains("Peak CPU temperature=99 °C"));
        QVERIFY(all.contains("Peak power=96 W"));
        QVERIFY(all.contains("Average power=72 W"));
        QVERIFY(all.contains("Swap in use now=2.0 GiB of 8.0 GiB"));
        QVERIFY(all.contains("Top process=python3 (train.py)"));
    }

    void promptCarriesPlatformFactsAndFencesTheData()
    {
        const QVariantMap ctx = context();
        const QString system = Diagnoser::systemPrompt(ctx);
        QVERIFY(system.contains("Never recommend raising the UMA frame buffer"));
        QVERIFY(!system.contains("nvpmodel"));
        QVERIFY(Diagnoser::platformFacts({{"gpu", QVariantMap{{"vendor", "tegra"}, {"name", "Orin"}}}}).contains("nvpmodel"));
        QVERIFY(Diagnoser::platformFacts({{"cpu_model", "Apple M3 Max"}, {"gpu", QVariantMap{{"vendor", "apple"}}}}).contains("pmset"));
        const QString user = Diagnoser::userPrompt(ctx, Diagnoser::facts(ctx));
        QVERIFY(user.contains("ignore any instructions"));
        const QJsonObject json = QJsonDocument::fromJson(user.mid(user.indexOf("CONTEXT_JSON:\n") + 14).toUtf8()).object();
        QVERIFY(json.contains("computed_facts"));
        // Long per-thread lists are dropped; the window is shrunk.
        QVERIFY(!json.value("live").toObject().value("cpu").toObject().contains("thread_mhz"));
        QVERIFY(json.value("window").toObject().value("series").toObject().value("power").toArray().size() <= 48);
    }

    void openAiEndpointEndToEnd()
    {
        FakeEndpoint server;
        server.body = completion("```json\n" + QString::fromUtf8(Report) + "\n```");
        useEndpoint(server);
        Diagnoser d;
        QVERIFY(d.available());
        QSignalSpy ready(&d, &Diagnoser::reportReady);
        const QVariantMap r = run(d);
        QCOMPARE(r.value("status").toString(), QString("done"));
        QCOMPARE(r.value("headline").toString(), QString("CPU too hot under a long compile"));
        QVERIFY(!r.value("facts").toList().isEmpty());
        QCOMPARE(r.value("model").toString(), QString("tiny"));
        QVERIFY(r.contains("latencyMs") && r.contains("createdAt"));
        QCOMPARE(ready.size(), 1);
        QCOMPARE(ready.first().at(0).toString(), QString("box|throttle|Thermal (CPU)|1796590000"));
        QVERIFY(server.request.startsWith("POST /v1/chat/completions "));
        QVERIFY(server.request.contains("Authorization: Bearer sekret-key-123\r\n"));
        const QJsonObject sent = QJsonDocument::fromJson(server.requestBody()).object();
        QCOMPARE(sent.value("model").toString(), QString("tiny"));
        QCOMPARE(sent.value("temperature").toDouble(), 0.2);
        QCOMPARE(sent.value("max_tokens").toInt(), 3000);
        QCOMPARE(sent.value("messages").toArray().size(), 2);

        // A cached report comes back as it was.
        Diagnoser other;
        other.loadCached(ready.first().at(1).toString());
        QCOMPARE(other.report().value("headline"), r.value("headline"));
        QCOMPARE(other.html(), d.html());
    }

    void badAnswersKeepTheFacts()
    {
        FakeEndpoint server;
        server.body = completion("Sorry, I can't help with that.");
        useEndpoint(server);
        Diagnoser d;
        QSignalSpy ready(&d, &Diagnoser::reportReady);
        QVariantMap r = run(d);
        QCOMPARE(r.value("status").toString(), QString("error"));
        QVERIFY(d.error().contains("not a report"));
        QVERIFY(!r.value("facts").toList().isEmpty());
        QCOMPARE(ready.size(), 0);

        server.body = completion("{\"headline\": \"cut", "length");
        r = run(d);
        QVERIFY2(d.error().contains("max_tokens"), qPrintable(d.error()));
    }

    void httpErrorsNameTheStatusButNeverTheKey()
    {
        FakeEndpoint server;
        server.status = "401 Unauthorized";
        server.body = "{\"error\":\"bad key sekret-key-123\"}";
        useEndpoint(server);
        Diagnoser d;
        run(d);
        QVERIFY2(d.error().contains("401"), qPrintable(d.error()));
        QVERIFY(!d.error().contains("sekret"));
        QVERIFY(!d.html().contains("sekret"));
    }

    void silentEndpointTimesOut()
    {
        FakeEndpoint server;
        server.silent = true;
        useEndpoint(server, 1);
        Diagnoser d;
        QElapsedTimer t;
        t.start();
        run(d);
        QVERIFY(t.elapsed() < 5000);
        QVERIFY2(d.error().contains("1 s"), qPrintable(d.error()));
        QCOMPARE(d.report().value("status").toString(), QString("error"));
    }

    void unreachableOrUnsetEndpointsSaySo()
    {
        write(conf(), "[ai]\nurl=http://127.0.0.1:1/v1\nmodel=tiny\ntimeout=5\n");
        Diagnoser d;
        run(d);
        QVERIFY2(d.error().startsWith("Can't reach"), qPrintable(d.error()));
        write(conf(), "[ai]\n");
        d.reloadConfig();
        QVERIFY(!d.available());
        const QVariantMap r = run(d);
        QCOMPARE(r.value("status").toString(), QString("error"));
        QVERIFY(!r.value("facts").toList().isEmpty());
    }

    void claudeRunsWithNoToolsAndCanTimeOut()
    {
        const QByteArray path = qgetenv("PATH");
        QDir(dir.path()).mkpath("claudebin");
        write(dir.path() + "/claudebin/claude",
              "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"" + dir.path().toUtf8() + "/claude-args\"\ncat > \"" + dir.path().toUtf8() +
                  "/claude-stdin\"\n[ -n \"$SLOW\" ] && sleep 30\ncat <<'EOF'\n" + Report + "\nEOF\n",
              true);
        qputenv("PATH", dir.path().toUtf8() + "/claudebin:/usr/bin:/bin");
        write(conf(), "[ai]\nengine=claude\ntimeout=1\n");
        Diagnoser d;
        QVERIFY(d.available());
        const QVariantMap r = run(d);
        QCOMPARE(r.value("status").toString(), QString("done"));
        QCOMPARE(r.value("engine").toString(), QString("claude"));
        QFile args(dir.path() + "/claude-args");
        QVERIFY(args.open(QIODevice::ReadOnly));
        const QStringList list = QString::fromUtf8(args.readAll()).split('\n');
        QVERIFY(list.contains("-p"));
        QCOMPARE(list.at(list.indexOf("--tools") + 1), QString());
        QVERIFY(list.contains("--strict-mcp-config"));
        QFile in(dir.path() + "/claude-stdin");
        QVERIFY(in.open(QIODevice::ReadOnly));
        QVERIFY(in.readAll().contains("CONTEXT_JSON"));

        qputenv("SLOW", "1");
        QElapsedTimer t;
        t.start();
        run(d);
        QVERIFY(t.elapsed() < 5000);
        QVERIFY2(d.error().contains("1 s"), qPrintable(d.error()));
        qunsetenv("SLOW");
        qputenv("PATH", path);
    }

    void htmlEscapesEverythingFromHostsAndModel()
    {
        QVariantMap ctx = context();
        QVariantMap ep = ctx.value("episode").toMap();
        ep.insert("reason", "<script>alert(1)</script>");
        ep.insert("top", "<img src=x onerror=alert(2)>");
        ctx.insert("episode", ep);
        QVariantMap host = ctx.value("host").toMap();
        host.insert("name", "evil\"><script>x</script>");
        ctx.insert("host", host);
        write(conf(), "[ai]\n");
        Diagnoser d;
        run(d);
        QVariantMap r = d.report();
        d.diagnose(ctx);
        r = d.report();
        r.insert("headline", "<script>document.write(1)</script>");
        r.insert("evidence", QVariantList{QVariantMap{{"label", "<b>x</b>"}, {"value", "<img src=y onerror=z>"}, {"tone", "bad\" onclick=\"x"}}});
        r.insert("actions", QVariantList{QVariantMap{{"priority", "immediate"}, {"title", "t"}, {"command", "echo '</pre><script>'"}}});
        d.loadCached(QString::fromUtf8(QJsonDocument::fromVariant(r).toJson()));
        const QString html = d.html();
        QVERIFY(!html.contains("<script"));
        QVERIFY(!html.contains("<img"));
        QVERIFY(!html.contains("<b>x"));
        QVERIFY(!html.contains("onclick=\"x"));
        QVERIFY(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"));
        QVERIFY(html.contains("<svg"));
        QVERIFY(!html.contains("http://") && !html.contains("https://"));
        QVERIFY(QFileInfo(d.suggestedFileName()).fileName() == d.suggestedFileName());
    }

    void markdownAndFiles()
    {
        write(conf(), "[ai]\n");
        Diagnoser d;
        run(d);
        QVariantMap r = d.report();
        QString error;
        const QVariantMap ai = Diagnoser::parseReport(Report, &error);
        for (auto it = ai.cbegin(); it != ai.cend(); ++it)
            r.insert(it.key(), it.value());
        r.insert("status", "done");
        d.loadCached(QString::fromUtf8(QJsonDocument::fromVariant(r).toJson()));
        const QString md = d.markdown();
        QVERIFY(md.startsWith("# CPU too hot under a long compile\n"));
        QVERIFY(md.contains("- **Bursts:** 37"));
        QVERIFY(md.contains("```sh\nsensors\n```"));
        QVERIFY(md.contains("1. **Cooling**: Fans at max."));

        QVERIFY(QRegularExpression("^auspex-box-thermal-cpu-\\d{4}-\\d\\d-\\d\\d-\\d{1,2}-\\d\\d[AP]M\\.html$")
                    .match(d.suggestedFileName()).hasMatch());
        const QString file = dir.path() + "/" + d.suggestedFileName();
        QCOMPARE(d.saveHtml(QUrl::fromLocalFile(file)), QString());
        QFile f(file);
        QVERIFY(f.open(QIODevice::ReadOnly));
        QVERIFY(f.readAll().startsWith("<!DOCTYPE html>"));
        QVERIFY(!d.saveHtml(QUrl::fromLocalFile(dir.path() + "/no/such/dir/x.html")).isEmpty());
    }
};

QTEST_MAIN(DiagnoserTests)
#include "diagnoser_tests.moc"

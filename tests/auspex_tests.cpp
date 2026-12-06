#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QTemporaryDir>
#include <QElapsedTimer>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QtTest>
#include <QSqlDatabase>
#include <QSqlQuery>
#include <QSettings>

#include "backend.h"
#include "historystore.h"
#include "hostconnection.h"

#include <QJsonDocument>
#include "theme.h"
#include "translator.h"

class AuspexTests : public QObject {
    Q_OBJECT

private slots:
    void hostsComeFromArgumentsThenConfigThenLocalhost()
    {
        QTemporaryDir dir;
        const QString config = dir.path() + "/hosts";
        QCOMPARE(Backend::loadHosts({"sw-nimo", "-x", "sw-nimo", "box2"}, config), QStringList({"sw-nimo", "box2"}));
        QCOMPARE(Backend::loadHosts({}, config), QStringList({"localhost"}));
        write(config, "# watched machines\nsw-nimo   # the AI box\n\nbox2\n");
        QCOMPARE(Backend::loadHosts({}, config), QStringList({"sw-nimo", "box2"}));
    }

    void addingHostsValidatesAndSaves()
    {
        QTemporaryDir dir;
        const QString config = dir.path() + "/auspex/hosts";
        Backend backend({"sw-nimo"}, config);
        QCOMPARE(backend.addHost("  "), QString("Enter a host name."));
        QVERIFY(!backend.addHost("-oProxyCommand=evil").isEmpty());
        QVERIFY(!backend.addHost("sw-nimo").isEmpty());
        QCOMPARE(backend.addHost("me@box2.lan"), QString());
        QCOMPARE(backend.hostNames(), QStringList({"sw-nimo", "me@box2.lan"}));
        QCOMPARE(backend.currentIndex(), 1);
        QCOMPARE(Backend::loadHosts({}, config), QStringList({"sw-nimo", "me@box2.lan"}));

        backend.removeHost(0);
        QCOMPARE(backend.hostNames(), QStringList({"me@box2.lan"}));
        QCOMPARE(backend.currentIndex(), 0);
        QCOMPARE(Backend::loadHosts({}, config), QStringList({"me@box2.lan"}));
        backend.removeHost(0);  // the last host stays
        QCOMPARE(backend.hostNames().size(), 1);
    }

    void commandLineHostsAreNotSaved()
    {
        QTemporaryDir dir;
        Backend backend({"sw-nimo"});
        QVERIFY(!backend.saves());
        QCOMPARE(backend.addHost("box2"), QString());
        QVERIFY(!QFile::exists(dir.path() + "/hosts"));
    }

    void commandUsesSshExceptForLocalhost()
    {
        QString program;
        QCOMPARE(HostConnection::command("localhost", &program), QStringList({"-I", "-u", "-"}));
        QCOMPARE(program, QString("python3"));
        const QStringList ssh = HostConnection::command("sw-nimo", &program);
        QCOMPARE(program, QString("ssh"));
        QVERIFY(ssh.contains("BatchMode=yes"));
        QCOMPARE(ssh.last(), QString("exec python3 -I -u -"));
        QCOMPARE(ssh.at(ssh.size() - 2), QString("sw-nimo"));
        // Nothing after "--" is read as an ssh option.
        QCOMPARE(ssh.at(ssh.size() - 3), QString("--"));
    }

    void hostsFileLinesThatLookLikeOptionsAreSkipped()
    {
        QTemporaryDir dir;
        const QString config = dir.path() + "/hosts";
        write(config, "-oProxyCommand=sh -c 'touch /tmp/x'\nsw-nimo\nbad host\n");
        QCOMPARE(Backend::loadHosts({}, config), QStringList({"sw-nimo"}));
    }

    void agentOutputIsBoundedAndSanitized()
    {
        HostConnection host("test");
        // Huge thread counts, long names and control characters from a
        // hostile host are clamped before anything uses them.
        host.handleLine("{\"type\":\"hello\",\"host\":\"bo\\u001b]0;pwn\\u0007x\",\"threads\":100000000}");
        QCOMPARE(host.hello().value("threads").toInt(), HostConnection::MaxThreads);
        QCOMPARE(host.hello().value("host").toString(), QString("bo]0;pwnx"));

        // CPU ids beyond the thread count, or repeated, are dropped.
        host.handleLine(R"({"type":"hello","threads":4,"ccds":[[0,1,1,2,3,4,999]],"cores":[{"id":0,"threads":[0,7]}]})");
        QCOMPARE(host.hello().value("ccds").toList().first().toList(), QVariantList({0, 1, 2, 3}));
        QCOMPARE(host.hello().value("cores").toList().first().toMap().value("threads").toList(), QVariantList({0}));

        QVariantList threads;
        for (int i = 0; i < 5000; ++i)
            threads << 1.0;
        const QVariantMap sample{{"type", "sample"},
                                 {"cpu", QVariantMap{{"util", 1}, {"threads", threads}}},
                                 {"processes", QVariantList{QVariantMap{{"name", QString(5000, 'a')}}}}};
        host.handleLine(QJsonDocument(QJsonObject::fromVariantMap(sample)).toJson(QJsonDocument::Compact));
        QCOMPARE(host.sample().value("cpu").toMap().value("threads").toList().size(), HostConnection::MaxList);
        QCOMPARE(host.sample().value("processes").toList().first().toMap().value("name").toString().size(),
                 HostConnection::MaxString);
    }

    void csvExportKeepsFormulasAsText()
    {
        QTemporaryDir dir;
        HistoryStore store(dir.path());
        const qint64 now = QDateTime::currentSecsSinceEpoch();
        const QVariantMap hello{{"gpu", QVariantMap{{"vendor", "amd"}, {"name", "gpu"}}}};
        const QVariantMap sample{{"gpu", QVariantMap{{"busy", 50.0}}},
                                 {"processes", QVariantList{QVariantMap{{"name", "=HYPERLINK(\"x\")"}, {"gpu", 50.0}}}}};
        store.record("box", hello, sample, now - 5);
        store.flush(now);
        const QByteArray csv = store.csv(store.gpuFor("box"), now - 60, now);
        QVERIFY2(csv.contains("\"'=HYPERLINK(\"\"x\"\")\""), csv.constData());
        QCOMPARE(QFileInfo(store.path()).permissions() & (QFileDevice::ReadOther | QFileDevice::ReadGroup), QFileDevice::Permissions());
    }

    void agentIsBundled()
    {
        QVERIFY(HostConnection::agentScript().contains("def main()"));
    }

    void samplesFillStateAndHistory()
    {
        HostConnection host("test");
        host.handleLine(R"({"type":"hello","host":"box","threads":32})");
        QCOMPARE(host.hello().value("host").toString(), QString("box"));

        host.handleLine("not json");
        QCOMPARE(host.status(), QString("idle"));

        const QByteArray sample = R"({"type":"sample","cpu":{"util":40},"gpu":{"busy":70,"socket_w":120},)"
                                  R"("memory":{"gtt_used":1073741824,"vram_used":1073741824},"npu":{"activity":5}})";
        host.handleLine(sample);
        QCOMPARE(host.status(), QString("live"));
        QCOMPARE(host.cpuHistory(), QVariantList({40.0}));
        QCOMPARE(host.gpuHistory(), QVariantList({70.0}));
        QCOMPARE(host.gpuMemoryHistory(), QVariantList({2.0}));
        QCOMPARE(host.powerHistory(), QVariantList({120.0}));
        QCOMPARE(host.sample().value("cpu").toMap().value("util").toInt(), 40);
    }

    void throttleHistoryKeepsOneEntryPerSample()
    {
        HostConnection host("test");
        host.handleLine(R"j({"type":"sample","cpu":{"util":1},"throttling":["Power (sustained)","Thermal (GPU)"]})j");
        host.handleLine(R"j({"type":"sample","cpu":{"util":1},"throttling":["Power (sustained)"]})j");
        const QVariantList history = host.throttleHistory();
        QCOMPARE(history.size(), 2);
        QCOMPARE(history.first().toList(), QVariantList({"Power (sustained)", "Thermal (GPU)"}));
    }

    void historyIsCappedAndPauseHoldsNumbers()
    {
        HostConnection host("test");
        for (int i = 0; i < HostConnection::HistoryLength + 30; ++i)
            host.handleLine(QByteArray(R"({"type":"sample","cpu":{"util":)") + QByteArray::number(i % 100) + "}}");
        QCOMPARE(host.cpuHistory().size(), HostConnection::HistoryLength);

        host.setPaused(true);
        host.handleLine(R"({"type":"sample","cpu":{"util":99.5}})");
        QVERIFY(host.sample().value("cpu").toMap().value("util").toDouble() != 99.5);
        QCOMPARE(host.cpuHistory().last().toDouble(), 99.5);
    }

    void elevationRefusesBadInputAndBuildsCommands()
    {
        HostConnection host("sw-nimo");
        host.elevate("two\nlines");
        QVERIFY(!host.elevated());
        QVERIFY(!host.elevationError().isEmpty());
        QString program;
        const QStringList agent = HostConnection::elevatedCommand("sw-nimo", &program);
        QCOMPARE(program, QString("ssh"));
        QCOMPARE(agent.at(agent.size() - 3), QString("--"));
        // The host must match known_hosts, and nothing is forwarded to it.
        QVERIFY(agent.contains("StrictHostKeyChecking=yes"));
        QVERIFY(agent.contains("ForwardAgent=no"));
        // One fixed sh script with absolute paths; the password reaches sudo
        // only through stdin, as one line followed by end of input.
        const QString remote = agent.last();
        QVERIFY(remote.startsWith("exec /bin/sh -c '"));
        QCOMPARE(remote.count('\''), 2);
        QVERIFY(remote.contains("/usr/bin/sudo -S -k -p \"\" -v"));
        QVERIFY(remote.contains("/usr/bin/sudo -S -p \"\" /usr/bin/python3 -I -u -c"));
        HostConnection::elevatedCommand("localhost", &program);
        QCOMPARE(program, QString("/bin/sh"));
        // The plain agent gets the same forwarding limits.
        QVERIFY(HostConnection::command("sw-nimo", &program).contains("ClearAllForwardings=yes"));
    }

    // With AUSPEX_TEST_SUDO_FILE naming a file whose first line is this
    // machine's sudo password, elevates localhost for real.
    void elevatedLocalAgentRunsAsRoot()
    {
        const QString file = qEnvironmentVariable("AUSPEX_TEST_SUDO_FILE");
        if (file.isEmpty())
            QSKIP("set AUSPEX_TEST_SUDO_FILE to test sudo for real");
        QFile f(file);
        QVERIFY(f.open(QIODevice::ReadOnly));
        const QString password = QString::fromUtf8(f.readLine()).trimmed();
        // AUSPEX_TEST_SUDO_HOST tries the ssh route to that host instead.
        HostConnection host(qEnvironmentVariable("AUSPEX_TEST_SUDO_HOST", "localhost"));
        host.elevate("not-the-password");
        QTRY_VERIFY_WITH_TIMEOUT(!host.elevating() && !host.elevationError().isEmpty(), 15000);
        QVERIFY(!host.elevated());
        host.elevate(password);
        QTRY_VERIFY2_WITH_TIMEOUT(host.hello().value("root").toBool(),
                                  qPrintable(host.status() + " | " + host.error() + " | " + host.elevationError()), 20000);
        QVERIFY(host.elevated());
        host.dropElevation();
        QTRY_VERIFY_WITH_TIMEOUT(host.hello().contains("root") && !host.hello().value("root").toBool(), 20000);
        host.stop();
    }

    void localAgentProducesSamples()
    {
        // Runs the real agent on this machine for one sample.
        QProcess python;
        python.setProcessEnvironment([] { auto e = QProcessEnvironment::systemEnvironment(); e.insert("AUSPEX_INTERVAL", "0.3"); return e; }());
        python.start("python3", {"-u", "-"});
        QVERIFY(python.waitForStarted());
        python.write(HostConnection::agentScript());
        python.closeWriteChannel();
        QByteArray out;
        QElapsedTimer timer;
        timer.start();
        while (out.count('\n') < 2 && timer.elapsed() < 10000) {
            python.waitForReadyRead(500);
            out += python.readAllStandardOutput();
        }
        python.kill();
        python.waitForFinished();
        const QList<QByteArray> lines = out.split('\n');
        QVERIFY2(lines.size() >= 2, out.constData());
        QCOMPARE(QJsonDocument::fromJson(lines[0]).object().value("type").toString(), QString("hello"));
        const QJsonObject sample = QJsonDocument::fromJson(lines[1]).object();
        QCOMPARE(sample.value("type").toString(), QString("sample"));
        QVERIFY(sample.value("cpu").toObject().value("threads").toArray().size() > 0);
        QVERIFY(sample.value("memory").toObject().value("total").toDouble() > 0);
    }

    void themeFallsBack()
    {
        QTemporaryDir dir;
        Theme theme(dir.path());
        QCOMPARE(theme.accent(), QString("#FFD60A"));
        QCOMPARE(theme.accentForeground(), QString("black"));
    }

    void themeReadsAccent()
    {
        QTemporaryDir dir;
        QDir(dir.path()).mkpath("theme");
        QFile colors(dir.path() + "/theme/colors.toml");
        QVERIFY(colors.open(QIODevice::WriteOnly));
        colors.write("accent = \"#112233\"\n");
        colors.close();

        Theme theme(dir.path());
        QCOMPARE(theme.accent(), QString("#112233"));
        QCOMPARE(theme.accentForeground(), QString("white"));
    }

    void themeFollowsHyprlandRounding()
    {
        QTemporaryDir dir;
        const QString response = dir.filePath("response.json"), command = dir.filePath("hyprctl");
        auto write = [](const QString &path, const QByteArray &data) {
            QFile file(path);
            return file.open(QIODevice::WriteOnly) && file.write(data) == data.size();
        };
        QVERIFY(write(command, "#!/bin/sh\ncat '" + response.toUtf8() + "'\n"));
        QVERIFY(QFile::setPermissions(command, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        QVERIFY(write(response, "{\"int\":0}"));

        // Rounding off (or no Hyprland) still gets soft 8 px corners.
        Theme theme(dir.path(), nullptr, command);
        QCOMPARE(theme.radius(), 8);
        QVERIFY(write(response, "{\"int\":6}"));
        QTRY_COMPARE(theme.radius(), 6);
        QVERIFY(write(response, "{\"int\":0}"));
        QTRY_COMPARE(theme.radius(), 8);
    }

    void themeModesAreSavedAndSystemFollowsOmarchy()
    {
        QTemporaryDir dir, config;
        // Keep the test's settings out of the real ~/.config/auspex.
        QSettings::setPath(QSettings::NativeFormat, QSettings::UserScope, config.path());
        QDir(dir.path()).mkpath("theme");

        Theme theme(dir.path());
        QCOMPARE(theme.mode(), QString("system"));
        QVERIFY(theme.dark());
        write(dir.path() + "/theme/light.mode", "");
        QTRY_VERIFY(!theme.dark());

        theme.cycleMode();
        QCOMPARE(theme.mode(), QString("light"));
        theme.cycleMode();
        QCOMPARE(theme.mode(), QString("dark"));
        QVERIFY(theme.dark());
        QCOMPARE(Theme(dir.path()).mode(), QString("dark"));
        // An override for screenshots isn't saved; nonsense is ignored.
        theme.setMode("light", false);
        QCOMPARE(Theme(dir.path()).mode(), QString("dark"));
        theme.setMode("sepia");
        QCOMPARE(theme.mode(), QString("light"));
        theme.cycleMode();
        QCOMPARE(theme.mode(), QString("dark"));
        theme.cycleMode();
        QCOMPARE(theme.mode(), QString("system"));
    }

    void themeTextReadsOnPanelsInBothPalettes()
    {
        QTemporaryDir dir, config;
        QSettings::setPath(QSettings::NativeFormat, QSettings::UserScope, config.path());
        Theme theme(dir.path());
        for (const QString mode : {"dark", "light"}) {
            theme.setMode(mode, false);
            const QList<QColor> text{theme.text(), theme.dim(), theme.faint(), theme.cpu(), theme.gpu(), theme.vram(),
                                     theme.npu(), theme.disk(), theme.net(), theme.warn(), theme.bad(), theme.good(),
                                     theme.kernel(), theme.temperature(), theme.accentText()};
            for (const QColor &c : text) {
                QVERIFY2(Theme::contrast(c, theme.panel()) >= 4.5, qPrintable(mode + " " + c.name()));
                QVERIFY2(Theme::contrast(c, theme.window()) >= 4.5 || c == theme.faint(), qPrintable(mode + " " + c.name()));
            }
            // Selection and hover tints must show on both surfaces.
            QVERIFY(theme.selected().alpha() > theme.hover().alpha() && theme.hover().alpha() > 0);
            QVERIFY(Theme::contrast(theme.border(), theme.panel()) > 1.15);
        }
        QVERIFY(theme.text() != QColor("#ebedf2"));
    }

    void translatorFallsBackToEnglish()
    {
        QTemporaryDir dir;
        Translator translator(dir.path() + "/language", dir.path());
        QCOMPARE(translator.language(), QString("en"));
        QVERIFY(translator.translate("Main", "Save").isNull());
    }

    void translatorFollowsTheLanguageFile()
    {
        QTemporaryDir dir;
        write(dir.path() + "/language", "pt-BR\n");
        write(dir.path() + "/pt.json", R"({"Save": "Guardar", "Open": "Abrir"})");
        write(dir.path() + "/pt-BR.json", R"({"Save": "Salvar"})");

        Translator translator(dir.path() + "/language", dir.path());
        QCOMPARE(translator.language(), QString("pt-BR"));
        QCOMPARE(translator.translate("Main", "Save"), QString("Salvar"));
        QCOMPARE(translator.translate("Main", "Open"), QString("Abrir"));
        QVERIFY(translator.translate("Main", "Quit").isNull());
    }

    void translatorPicksPluralForms()
    {
        QTemporaryDir dir;
        write(dir.path() + "/language", "ru\n");
        write(dir.path() + "/en.json", R"({"%n clips": {"one": "%n clip", "other": "%n clips"}})");
        write(dir.path() + "/ru.json", R"({"%n clips": {"one": "%n клип", "few": "%n клипа", "many": "%n клипов", "other": "%n клипа"}})");

        Translator translator(dir.path() + "/language", dir.path());
        QCOMPARE(translator.translate("Main", "%n clips", nullptr, 21), QString("%n клип"));
        QCOMPARE(translator.translate("Main", "%n clips", nullptr, 22), QString("%n клипа"));
        QCOMPARE(translator.translate("Main", "%n clips", nullptr, 25), QString("%n клипов"));
        QCOMPARE(Translator::pluralCategory("ar", 11), QString("many"));
        QCOMPARE(Translator::pluralCategory("ja", 1), QString("other"));
    }

    void historyRecordsRollsUpAndQueries()
    {
        QTemporaryDir dir;
        const qint64 now = QDateTime::currentSecsSinceEpoch() / 600 * 600;
        const QVariantMap hello{{"gpu", QVariantMap{{"vendor", "amd"}, {"name", "Radeon 8060S"}, {"unified", true}}}};
        {
            HistoryStore store(dir.path());
            QVERIFY(store.isOpen());
            QVERIFY(store.recording());
            // A second auspex can read but not write while the first records.
            HistoryStore other(dir.path());
            QVERIFY(!other.recording());
            // Twenty minutes of samples, busy 0..99 and 150 W throughout.
            for (qint64 t = now - 1200; t < now; ++t) {
                const QVariantMap sample{
                    {"gpu", QVariantMap{{"busy", double(t % 100)}, {"power_w", 150.0}, {"temp_c", 60.0}, {"dram_pct", 20.0}}},
                    {"memory", QVariantMap{{"gtt_used", 2.0 * 1073741824}, {"vram_used", 0}}},
                    {"cpu", QVariantMap{{"util", 10.0}}},
                    {"throttling", QVariantList{}},
                    {"processes", QVariantList{QVariantMap{{"name", "llama-server"}, {"gpu", 90.0}, {"gpu_mem", 1e9}}}}};
                store.record("box", hello, sample, t);
            }
            store.flush(now);
            const QVariantList gpus = store.gpus();
            QCOMPARE(gpus.size(), 1);
            const int id = store.gpuFor("box");
            QVERIFY(id >= 0);

            const QVariantMap s = store.summary(id, now - 1200, now);
            QCOMPARE(s.value("seconds").toInt(), 1200);
            QCOMPARE(s.value("busy_max").toDouble(), 99.0);
            QCOMPARE(s.value("energy_j").toDouble(), 150.0 * 1200);
            QCOMPARE(s.value("throttled_s").toDouble(), 0.0);
            QCOMPARE(s.value("top").toList().value(0).toMap().value("name").toString(), QString("llama-server"));

            const QVariantMap q = store.query(id, now - 1200, now, 120);
            QCOMPARE(q.value("tier").toString(), QString("s1"));
            QCOMPARE(q.value("step").toInt(), 10);
            const QVariantList busy = q.value("series").toMap().value("busy").toList();
            QCOMPARE(busy.size(), q.value("count").toInt());
            QVERIFY(!qIsNaN(busy.at(0).toDouble()));
            QCOMPARE(q.value("series").toMap().value("mem_gib").toList().at(0).toDouble(), 2.0);
            QCOMPARE(q.value("top").toList().at(0).toString(), QString("llama-server"));

            // Minutes and ten-minute spans were rolled up with their peaks.
            const QByteArray csv = store.csv(id, now - 1200, now);
            QCOMPARE(csv.count('\n'), 1201);
            QVERIFY(csv.startsWith("time,busy,"));
        }
        // Rolled-up tables answer for ranges past a day ago.
        int step = 0;
        QCOMPARE(HistoryStore::tierFor(now - 3 * 86400, now, now, &step), QString("m1"));
        QCOMPARE(step, 60);
        QCOMPARE(HistoryStore::tierFor(now - 200 * 86400, now, now, &step), QString("m10"));
        QCOMPARE(step, 600);
    }

    void historyRollupAveragesMinutes()
    {
        QTemporaryDir dir;
        const qint64 now = QDateTime::currentSecsSinceEpoch() / 600 * 600;
        const QVariantMap hello{{"gpu", QVariantMap{{"vendor", "nvidia"}, {"name", "T400"}}}};
        HistoryStore store(dir.path());
        for (qint64 t = now - 600; t < now; ++t)
            store.record("card", hello, {{"gpu", QVariantMap{{"busy", t % 60 < 30 ? 100.0 : 0.0}, {"power_w", 30.0}}},
                                         {"throttling", QVariantList{t % 60 < 6 ? "Power" : QVariant()}.mid(t % 60 < 6 ? 0 : 1)}}, t);
        store.flush(now);
        // Read the minute table straight, as the 30-day view would.
        QSqlDatabase db = QSqlDatabase::addDatabase("QSQLITE", "check");
        db.setDatabaseName(store.path());
        QVERIFY(db.open());
        {
            QSqlQuery q(db);
            QVERIFY(q.exec("SELECT count(*), avg(busy), max(busy_max), sum(n), sum(throttled * n) FROM m1"));
            QVERIFY(q.next());
            QCOMPARE(q.value(0).toInt(), 10);
            QCOMPARE(q.value(1).toDouble(), 50.0);
            QCOMPARE(q.value(2).toDouble(), 100.0);
            QCOMPARE(q.value(3).toInt(), 600);
            QCOMPARE(q.value(4).toDouble(), 60.0);
            QVERIFY(q.exec("SELECT count(*), sum(n), busy FROM m10"));
            QVERIFY(q.next());
            QCOMPARE(q.value(0).toInt(), 1);
            QCOMPARE(q.value(1).toInt(), 600);
            QCOMPARE(q.value(2).toDouble(), 50.0);
        }
        db.close();
        db = QSqlDatabase();
        QSqlDatabase::removeDatabase("check");
    }

private:
    static void write(const QString &path, const QByteArray &contents)
    {
        QFile file(path);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write(contents);
    }
};

QTEST_MAIN(AuspexTests)
#include "auspex_tests.moc"

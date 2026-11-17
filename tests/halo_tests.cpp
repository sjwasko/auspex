#include <QDir>
#include <QFile>
#include <QTemporaryDir>
#include <QElapsedTimer>
#include <QJsonArray>
#include <QJsonObject>
#include <QProcess>
#include <QtTest>

#include "backend.h"
#include "hostconnection.h"

#include <QJsonDocument>
#include "theme.h"
#include "translator.h"

class HaloTests : public QObject {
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
        const QString config = dir.path() + "/halo/hosts";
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
        QCOMPARE(HostConnection::command("localhost", &program), QStringList({"-u", "-"}));
        QCOMPARE(program, QString("python3"));
        const QStringList ssh = HostConnection::command("sw-nimo", &program);
        QCOMPARE(program, QString("ssh"));
        QVERIFY(ssh.contains("BatchMode=yes"));
        QCOMPARE(ssh.last(), QString("exec python3 -u -"));
        QCOMPARE(ssh.at(ssh.size() - 2), QString("sw-nimo"));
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

    void localAgentProducesSamples()
    {
        // Runs the real agent on this machine for one sample.
        QProcess python;
        python.setProcessEnvironment([] { auto e = QProcessEnvironment::systemEnvironment(); e.insert("HALO_INTERVAL", "0.3"); return e; }());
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

        Theme theme(dir.path(), nullptr, command);
        QCOMPARE(theme.radius(), 0);
        QVERIFY(write(response, "{\"int\":6}"));
        QTRY_COMPARE(theme.radius(), 6);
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

private:
    static void write(const QString &path, const QByteArray &contents)
    {
        QFile file(path);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write(contents);
    }
};

QTEST_MAIN(HaloTests)
#include "halo_tests.moc"

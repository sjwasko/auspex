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
#include <QSqlError>
#include <QSignalSpy>
#include <QSettings>

#include "backend.h"
#include "historystore.h"
#include "hostconnection.h"

#include <QJsonDocument>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickWindow>
#include "diagnoser.h"
#include "graphitem.h"
#include "theme.h"
#include "translator.h"
#include "throttle.h"

class AuspexTests : public QObject {
    Q_OBJECT

private slots:
    // Before any test loads QML, as main.cpp does.
    void initTestCase() { QQuickStyle::setStyle("Material"); }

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
            // Core cards and other muted surfaces carry the three greys.
            for (const QColor &c : {theme.text(), theme.dim(), theme.faint()})
                QVERIFY2(Theme::contrast(c, theme.panelRaised()) >= 4.5, qPrintable(mode + " raised " + c.name()));
            // A focus ring has to be seen on every surface (WCAG 1.4.11).
            for (const QColor &c : {theme.window(), theme.sidebar(), theme.panel()})
                QVERIFY(Theme::contrast(theme.ring(), c) >= 3);
            // Selection and hover tints must show on both surfaces.
            QVERIFY(theme.selected().alpha() > theme.hover().alpha() && theme.hover().alpha() > 0);
            QVERIFY(Theme::contrast(theme.border(), theme.panel()) > 1.15);
        }
        QVERIFY(theme.text() != QColor("#ebedf2"));
    }

    // A badge is as wide as its words, and shortens them when it is squeezed.
    void badgesFitTheirText()
    {
        QTemporaryDir dir;
        Theme theme(dir.path());
        QQmlEngine engine;
        engine.rootContext()->setContextProperty("theme", &theme);
        QQmlComponent component(&engine);
        component.setData("import QtQuick\nimport 'qrc:/'\nItem { property real wide: a.width; property real narrow: b.width\n"
                          "Badge { id: a; text: 'THERMAL THROTTLE'; dot: true } Badge { id: b; text: 'A' } }", QUrl("qrc:/t.qml"));
        QScopedPointer<QObject> item(component.create());
        QVERIFY2(item, qPrintable(component.errorString()));
        QVERIFY(item->property("wide").toReal() > 80);
        QVERIFY(item->property("narrow").toReal() > 18 && item->property("narrow").toReal() < 40);
    }

    // The whole window, driven by keys alone: Tab reaches the controls,
    // Space and Enter press what has the ring, and the single-key shortcuts
    // still work when nothing has it.
    void windowWorksFromTheKeyboard()
    {
        QTemporaryDir dir, config;
        QSettings::setPath(QSettings::NativeFormat, QSettings::UserScope, config.path());
        qmlRegisterType<GraphItem>("Auspex", 1, 0, "Graph");
        Translator translator;
        Theme theme(dir.path());
        HistoryStore history(dir.path());
        Backend backend({"one.invalid", "two.invalid"}, QString());
        Diagnoser diagnoser;
        QQmlApplicationEngine engine;
        QStringList warnings;
        connect(&engine, &QQmlEngine::warnings, this, [&](const QList<QQmlError> &list) {
            for (const auto &w : list) warnings << w.toString();
        });
        auto *root = engine.rootContext();
        root->setContextProperty("translator", &translator);
        root->setContextProperty("theme", &theme);
        root->setContextProperty("backend", &backend);
        root->setContextProperty("history", &history);
        root->setContextProperty("diagnoser", &diagnoser);
        root->setContextProperty("screenshotPath", "");
        root->setContextProperty("screenshotSize", "");
        root->setContextProperty("startPage", "overview");
        root->setContextProperty("startDialog", "");
        root->setContextProperty("startRange", QVariant(0));
        engine.load(QUrl("qrc:/Main.qml"));
        auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().value(0));
        QVERIFY(window);
        window->requestActivate();
        QVERIFY(QTest::qWaitForWindowActive(window));
        auto label = [&] {
            auto *item = window->activeFocusItem();
            return !item ? QString() : item->property("label").isValid() ? item->property("label").toString() : item->property("text").toString();
        };
        auto tabTo = [&](const QString &start) {
            for (int i = 0; i < 40; ++i) {
                QTest::keyClick(window, Qt::Key_Tab);
                if (label().startsWith(start)) return true;
            }
            return false;
        };

        // Shortcuts, with nothing focused.
        QTest::keyClick(window, Qt::Key_G);
        QCOMPARE(window->property("page").toString(), QString("gpu"));
        QTest::keyClick(window, Qt::Key_Tab, Qt::ControlModifier);
        QCOMPARE(window->property("page").toString(), QString("history"));

        // Tab, then Space or Enter.
        QVERIFY(tabTo("CPU"));
        QVERIFY(window->property("onButton").toBool());
        QTest::keyClick(window, Qt::Key_Space);
        QCOMPARE(window->property("page").toString(), QString("cpu"));
        // The host drop-down: open it, move, pick. Space and Esc are its own.
        QVERIFY(tabTo("Host: one.invalid"));
        auto listOpen = [&] { return window->property("menuOpen").toBool(); };
        auto inList = [&] {
            for (auto *item = window->activeFocusItem(); item; item = item->parentItem())
                if (item->objectName() == "hostList") return listOpen();
            return false;
        };
        QTest::keyClick(window, Qt::Key_Space);
        QTRY_VERIFY(inList());
        QTest::keyClick(window, Qt::Key_Escape);
        QTRY_VERIFY(!listOpen());
        QCOMPARE(window->property("page").toString(), QString("cpu"));
        QVERIFY(label().startsWith("Host: "));
        QTest::keyClick(window, Qt::Key_Return);
        QTRY_VERIFY(inList());
        QTest::keyClick(window, Qt::Key_Down);
        QTest::keyClick(window, Qt::Key_Space);
        QCOMPARE(backend.currentIndex(), 1);
        QTRY_VERIFY(!listOpen());
        // Ctrl+number still switches, with the list open or not.
        QTest::keyClick(window, Qt::Key_1, Qt::ControlModifier);
        QCOMPARE(backend.currentIndex(), 0);
        QTest::keyClick(window, Qt::Key_Return);
        QTRY_VERIFY(inList());
        QTest::keyClick(window, Qt::Key_2, Qt::ControlModifier);
        QCOMPARE(backend.currentIndex(), 1);
        QTRY_VERIFY(!listOpen());
        QVERIFY(label().startsWith("Host: two.invalid"));

        // The Menu key opens the host's menu; its last row removes the host.
        QTest::keyClick(window, Qt::Key_Menu);
        for (int i = 0; i < 3 && label() != "Remove from dashboard"; ++i) {
            QTest::keyClick(window, Qt::Key_Down);
            QTest::qWait(30);
        }
        QCOMPARE(label(), QString("Remove from dashboard"));
        QTest::keyClick(window, Qt::Key_Return);
        QTRY_COMPARE(backend.hosts().size(), 1);
        QTRY_VERIFY(label() != "Remove from dashboard");
        QTRY_VERIFY(!listOpen());
        QVERIFY(tabTo("Host: one.invalid"));

        // Esc lets go of the button first, then goes back to the overview.
        QTest::keyClick(window, Qt::Key_Escape);
        QVERIFY(!window->property("onButton").toBool());
        QCOMPARE(window->property("page").toString(), QString("cpu"));
        QTest::keyClick(window, Qt::Key_Escape);
        QCOMPARE(window->property("page").toString(), QString("overview"));

        // A button opens the dialog, which takes the keys; a bad name is refused.
        QVERIFY(tabTo("+ Add host"));
        QTest::keyClick(window, Qt::Key_Return);
        QTRY_VERIFY(window->activeFocusItem() && window->activeFocusItem()->property("placeholderText").isValid());
        QTest::keyClick(window, Qt::Key_Minus);
        QTest::keyClick(window, Qt::Key_Return);
        QVERIFY(window->activeFocusItem()->property("invalid").toBool());
        QCOMPARE(backend.hosts().size(), 1);
        QTest::keyClick(window, Qt::Key_Escape);
        QTRY_VERIFY(!window->activeFocusItem() || !window->activeFocusItem()->property("placeholderText").isValid());

        // While Alerts covers the page, Tab never lands under it.
        QTRY_VERIFY(window->property("shortcutsFree").toBool());   // the dialog has faded out
        QTest::keyClick(window, Qt::Key_F);
        QVERIFY(!window->property("shortcutsFree").toBool());
        for (int i = 0; i < 20; ++i) {
            QTest::keyClick(window, Qt::Key_Tab);
            QVERIFY2(!label().startsWith("+ Add host") && !label().startsWith("Host: "), qPrintable(label()));
        }
        QVERIFY2(warnings.isEmpty(), qPrintable(warnings.join("\n")));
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

    // A file made by auspex 0.0.2 (schema 0), built here exactly as that
    // version creates it, gains the new columns and tables in place.
    void historyMigratesAnOldFile()
    {
        QTemporaryDir dir;
        const QString path = dir.path() + "/history.db";
        const QString metrics = "busy REAL, mhz REAL, temp REAL, power REAL, gfx_power REAL, mem_gib REAL, bandwidth REAL, "
                                "dram_gbs REAL, media REAL, enc REAL, dec REAL, cpu REAL, throttled REAL, held REAL";
        const QString peaks = "busy_max REAL, temp_max REAL, power_max REAL, bandwidth_max REAL";
        // 0.0.2's own INSERT, which names its columns.
        const QString oldInsert = "INSERT OR REPLACE INTO s1 (gpu, t, busy, mhz, temp, power, gfx_power, mem_gib, bandwidth, "
                                  "dram_gbs, media, enc, dec, cpu, throttled, held, top_proc, top_gpu) "
                                  "VALUES (1, %1, 50, 1000, 60, 100, 50, 2, 10, 1, 0, 0, 0, 10, 0, 0, 'old-proc', 1)";
        const qint64 now = QDateTime::currentSecsSinceEpoch() / 600 * 600;
        {
            QSqlDatabase db = QSqlDatabase::addDatabase("QSQLITE", "old");
            db.setDatabaseName(path);
            QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY(q.exec("PRAGMA journal_mode=WAL"));
            QVERIFY(q.exec("CREATE TABLE IF NOT EXISTS gpus (id INTEGER PRIMARY KEY, host TEXT NOT NULL, key TEXT NOT NULL, "
                           "name TEXT, vendor TEXT, UNIQUE(host, key))"));
            QVERIFY(q.exec("CREATE TABLE IF NOT EXISTS s1 (gpu INTEGER, t INTEGER, " + metrics +
                           ", top_proc TEXT, top_gpu REAL, PRIMARY KEY (gpu, t)) WITHOUT ROWID"));
            for (const char *table : {"m1", "m10"})
                QVERIFY(q.exec(QString("CREATE TABLE IF NOT EXISTS %1 (gpu INTEGER, t INTEGER, %2, %3, n INTEGER, top_proc TEXT, "
                                       "PRIMARY KEY (gpu, t)) WITHOUT ROWID").arg(table, metrics, peaks)));
            QVERIFY(q.exec("INSERT INTO gpus (id, host, key, name, vendor) VALUES (1, 'hostA', 'amd:0', 'Radeon', 'amd')"));
            QVERIFY(q.exec(oldInsert.arg(now - 100)));
        }
        QSqlDatabase::removeDatabase("old");

        auto columns = [](QSqlDatabase &db, const QString &table) {
            QStringList names;
            QSqlQuery q(db);
            q.exec("PRAGMA table_info(" + table + ")");
            while (q.next())
                names << q.value(1).toString();
            return names;
        };
        {
            HistoryStore store(dir.path());
            QVERIFY(store.isOpen());
            QVERIFY(store.recording());
            QVERIFY2(store.error().isEmpty(), qPrintable(store.error()));
            const QVariantMap hello{{"gpu", QVariantMap{{"vendor", "amd"}, {"name", "Radeon"}}}};
            store.record("hostA", hello, {{"gpu", QVariantMap{{"busy", 70.0}}}, {"cpu", QVariantMap{{"temp_c", 81.5}}},
                                          {"throttling", QVariantList{"Thermal (CPU)"}}}, now - 50);
            store.flush(now);
            const QVariantMap s = store.summary(store.gpuFor("hostA"), now - 200, now);
            QCOMPARE(s.value("seconds").toInt(), 2);
            QCOMPARE(s.value("cpu_temp_max").toDouble(), 81.5);
            QCOMPARE(s.value("thermal_seconds").toDouble(), 1.0);
        }
        {
            QSqlDatabase db = QSqlDatabase::addDatabase("QSQLITE", "check");
            db.setDatabaseName(path);
            QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY(q.exec("PRAGMA user_version") && q.next());
            QCOMPARE(q.value(0).toInt(), HistoryStore::SchemaVersion);
            for (const char *c : {"cpu_temp", "thermal", "throttle_mask", "tok_read", "tok_read_s", "tok_write", "tok_write_s"})
                QVERIFY(columns(db, "s1").contains(c));
            for (const char *table : {"m1", "m10"})
                for (const char *c : {"cpu_temp", "thermal", "cpu_temp_max", "throttle_mask", "tok_read", "tok_write_s"})
                    QVERIFY(columns(db, table).contains(c));
            for (const char *table : {"thr_m1", "thr_m10", "episodes", "reports"})
                QVERIFY2(!columns(db, table).isEmpty(), table);
            // The old row is intact; the new one has the new columns.
            QVERIFY(q.exec(QString("SELECT top_proc, busy, throttle_mask FROM s1 WHERE t = %1").arg(now - 100)) && q.next());
            QCOMPARE(q.value(0).toString(), QString("old-proc"));
            QCOMPARE(q.value(1).toDouble(), 50.0);
            QVERIFY(q.value(2).isNull());
            QVERIFY(q.exec(QString("SELECT cpu_temp, throttle_mask FROM s1 WHERE t = %1").arg(now - 50)) && q.next());
            QCOMPARE(q.value(0).toDouble(), 81.5);
            QCOMPARE(q.value(1).toLongLong(), qint64(1) << Throttle::bit("Thermal (CPU)"));
            // 0.0.2 can still write to the migrated file.
            QVERIFY2(q.exec(oldInsert.arg(now - 10)), qPrintable(q.lastError().text()));
        }
        QSqlDatabase::removeDatabase("check");
        // Opening it again changes nothing.
        HistoryStore again(dir.path());
        QVERIFY(again.error().isEmpty());
        QCOMPARE(again.summary(again.gpuFor("hostA"), now - 200, now).value("seconds").toInt(), 3);
    }

    void throttleBitsAreStable()
    {
        QCOMPARE(Throttle::bit("PROCHOT"), 0);
        QCOMPARE(Throttle::bit("Power (fast)"), 2);
        QCOMPARE(Throttle::bit("made up"), Throttle::OtherBit);
        QCOMPARE(Throttle::label(Throttle::OtherBit), QString("Other"));
        QCOMPARE(Throttle::reasons(Throttle::mask({"Thermal (GPU)", "Power (fast)"})), QStringList({"Power (fast)", "Thermal (GPU)"}));
        QVERIFY(Throttle::thermal("Thermal pressure") && Throttle::thermal("PROCHOT") && !Throttle::thermal("Power brake"));
    }

    // Speeds count only the time a model worked, in every table, and totals
    // survive the rollups.
    void tokensRollUp()
    {
        QTemporaryDir dir;
        const qint64 now = QDateTime::currentSecsSinceEpoch() / 600 * 600;
        const QVariantMap hello{{"gpu", QVariantMap{{"vendor", "amd"}, {"name", "gpu"}}}};
        HistoryStore store(dir.path());
        // Each minute: 1 s reading 1,000 tokens, 9 s writing 50 a second,
        // then idle; for its last 20 s no model server at all.
        for (qint64 t = now - 600; t < now; ++t) {
            const int s = t % 60;
            QVariant llm;
            if (s < 40)
                llm = QVariantMap{{"read_tok", s == 0 ? 1000 : 0}, {"read_s", s == 0 ? 1 : 0},
                                  {"write_tok", s > 0 && s < 10 ? 50 : 0}, {"write_s", s > 0 && s < 10 ? 1 : 0}};
            store.record("hostA", hello, {{"gpu", QVariantMap{{"busy", 50.0}}}, {"llm", llm}}, t);
        }
        // An agent from before 0.2.4 says nothing about models.
        store.record("old", hello, {{"gpu", QVariantMap{{"busy", 50.0}}}}, now - 5);
        store.flush(now);
        const int id = store.gpuFor("hostA");
        for (qint64 from : {now - 600, now - 2 * 86400, now - 40 * 86400}) {
            const QVariantMap s = store.summary(id, from, now);
            QCOMPARE(qRound(s.value("tok_read").toDouble()), 10000);
            QCOMPARE(qRound(s.value("tok_write").toDouble()), 4500);
            QCOMPARE(qRound(s.value("read_tps").toDouble()), 1000);
            QCOMPARE(qRound(s.value("write_tps").toDouble()), 50);
        }
        const QVariantMap series = store.query(id, now - 600, now, 11).value("series").toMap();
        QCOMPARE(qRound(series.value("write_tps").toList().at(1).toDouble()), 50);
        QVERIFY(store.summary(store.gpuFor("old"), now - 600, now).value("read_tps").isNull());
        const QList<QByteArray> csv = store.csv(id, now - 600, now).split('\n');
        QVERIFY(csv.at(0).endsWith("tok_write_s,read_tps,write_tps,top_process"));
        QCOMPARE(csv.at(1).count(','), csv.at(0).count(','));
    }

    void throttleReasonsRollUp()
    {
        QTemporaryDir dir;
        const qint64 now = QDateTime::currentSecsSinceEpoch() / 600 * 600;
        const QVariantMap hello{{"gpu", QVariantMap{{"vendor", "amd"}, {"name", "gpu"}}}};
        HistoryStore store(dir.path());
        // Ten minutes: each minute 30 s of Power (fast), 6 s of which also
        // Thermal (GPU), and 3 s of a reason no table knows.
        for (qint64 t = now - 600; t < now; ++t) {
            QVariantList reasons;
            if (t % 60 < 30)
                reasons << "Power (fast)";
            if (t % 60 < 6)
                reasons << "Thermal (GPU)";
            if (t % 60 >= 50 && t % 60 < 53)
                reasons << "Something new";
            store.record("hostA", hello, {{"gpu", QVariantMap{{"busy", 50.0}}}, {"throttling", reasons}}, t);
        }
        store.flush(now);
        const int id = store.gpuFor("hostA");
        auto check = [](const QVariantMap &s) {
            const QVariantList by = s.value("throttled_by_reason").toList();
            QCOMPARE(by.size(), 3);
            QCOMPARE(by.at(0).toMap().value("reason").toString(), QString("Power (fast)"));
            QCOMPARE(by.at(0).toMap().value("seconds").toDouble(), 300.0);
            QCOMPARE(by.at(1).toMap().value("reason").toString(), QString("Thermal (GPU)"));
            QCOMPARE(by.at(1).toMap().value("seconds").toDouble(), 60.0);
            QCOMPARE(by.at(2).toMap().value("reason").toString(), QString("Other"));
            QCOMPARE(by.at(2).toMap().value("seconds").toDouble(), 30.0);
            QCOMPARE(s.value("thermal_seconds").toDouble(), 60.0);
            QCOMPARE(s.value("throttled_s").toDouble(), 330.0);
        };
        // From the seconds, then (a range past a day ago) from the minutes.
        const QVariantMap raw = store.summary(id, now - 600, now);
        QCOMPARE(raw.value("tier").toString(), QString("s1"));
        check(raw);
        const QVariantMap minutes = store.summary(id, now - 2 * 86400, now);
        QCOMPARE(minutes.value("tier").toString(), QString("m1"));
        check(minutes);
        const QVariantMap tens = store.summary(id, now - 60 * 86400, now);
        QCOMPARE(tens.value("tier").toString(), QString("m10"));
        check(tens);
        // Each minute's mask holds every reason seen in it.
        const qint64 all = Throttle::mask({"Power (fast)", "Thermal (GPU)", "Something new"});
        const QVariantMap q = store.query(id, now - 600, now, 10);
        QCOMPARE(qint64(q.value("series").toMap().value("throttle_mask").toList().at(0).toDouble()), all);
        QCOMPARE(store.throttleReasons(double(all)).size(), 3);
        QSqlDatabase db = QSqlDatabase::addDatabase("QSQLITE", "thr");
        db.setDatabaseName(store.path());
        QVERIFY(db.open());
        {
            QSqlQuery sql(db);
            QVERIFY(sql.exec("SELECT count(*), min(throttle_mask), max(throttle_mask) FROM m1") && sql.next());
            QCOMPARE(sql.value(0).toInt(), 10);
            QCOMPARE(sql.value(1).toLongLong(), all);
            QCOMPARE(sql.value(2).toLongLong(), all);
            QVERIFY(sql.exec(QString("SELECT count(*), sum(seconds) FROM thr_m1 WHERE bit = %1").arg(Throttle::bit("Power (fast)"))) && sql.next());
            QCOMPARE(sql.value(0).toInt(), 10);
            QCOMPARE(sql.value(1).toInt(), 300);
        }
        db.close();
        db = QSqlDatabase();
        QSqlDatabase::removeDatabase("thr");
    }

    void episodesAndReportsRoundTrip()
    {
        QTemporaryDir dir;
        HistoryStore store(dir.path());
        const qint64 now = QDateTime::currentSecsSinceEpoch();
        const QVariantMap episode{{"key", QString("hostA|throttle|Power (fast)|%1").arg(now - 100)}, {"host", "hostA"},
                                  {"kind", "throttle"}, {"category", "power"}, {"severity", "info"},
                                  {"reason", "Power (fast)"}, {"start", double(now - 100) * 1000}, {"end", double(now - 40) * 1000},
                                  {"active", false}, {"bursts", 12}, {"peakWatts", 96.5}, {"top", "python3 (train.py)"}};
        store.recordEpisode(episode);
        // Only the store holding the lock writes.
        HistoryStore reader(dir.path());
        reader.recordEpisode(QVariantMap{{"key", "hostB|x|y|1"}, {"host", "hostB"}, {"start", double(now) * 1000}, {"end", double(now) * 1000}});
        reader.flush(now);
        store.flush(now);
        QCOMPARE(store.episodes("", now - 3600, now), QVariantList({episode}));
        QCOMPARE(store.episodes("hostA", now - 50, now - 45).size(), 1);
        QVERIFY(store.episodes("hostB", now - 3600, now).isEmpty());
        QVERIFY(store.episodes("", now - 30, now).isEmpty());

        QCOMPARE(store.report("nope"), QString());
        for (int i = 0; i < HistoryStore::ReportKeep + 5; ++i)
            store.saveReport(QString("k%1").arg(i), QString("{\"n\":%1}").arg(i));
        QCOMPARE(store.report("k204"), QString("{\"n\":204}"));
        QCOMPARE(store.report("k0"), QString());
        QCOMPARE(store.report("k5"), QString("{\"n\":5}"));
    }

    // Power (fast) flickering on and off every second for a minute is one
    // episode with many bursts, over 10 s after the last.
    void flickerIsOneEpisode()
    {
        HostConnection host("hostA");
        QSignalSpy changed(&host, &HostConnection::activeEpisodesChanged);
        QSignalSpy closed(&host, &HostConnection::episodeClosed);
        const qint64 t0 = 1700000000000;
        auto sample = [&](qint64 s, bool on) {
            const QVariantMap m{{"type", "sample"}, {"cpu", QVariantMap{{"util", 1}}},
                                {"throttling", on ? QVariantList{"Power (fast)"} : QVariantList{}},
                                {"processes", QVariantList{QVariantMap{{"name", "python3"}, {"cmd", "train.py"}, {"gpu", 90}}}}};
            host.handleLine(QJsonDocument(QJsonObject::fromVariantMap(m)).toJson(QJsonDocument::Compact), t0 + s * 1000);
        };
        for (int s = 0; s < 60; ++s)
            sample(s, s % 2 == 0);
        QCOMPARE(host.activeEpisodes().size(), 1);
        QCOMPARE(host.activeEpisodes().at(0).toMap().value("bursts").toInt(), 30);
        for (int s = 60; s < 68; ++s)
            sample(s, false);
        QCOMPARE(host.activeEpisodes().size(), 1);
        QCOMPARE(closed.size(), 0);
        sample(68, false);
        QVERIFY(host.activeEpisodes().isEmpty());
        QCOMPARE(closed.size(), 1);
        const QVariantMap e = closed.at(0).at(0).toMap();
        QCOMPARE(e.value("key").toString(), QString("hostA|throttle|Power (fast)|%1").arg(t0 / 1000));
        QCOMPARE(e.value("bursts").toInt(), 30);
        QCOMPARE(e.value("start").toDouble(), double(t0));
        QCOMPARE(e.value("end").toDouble(), double(t0 + 58000));
        QCOMPARE(e.value("category").toString(), QString("power"));
        QCOMPARE(e.value("severity").toString(), QString("info"));
        QCOMPARE(e.value("top").toString(), QString("python3 (train.py)"));
        QCOMPARE(e.value("active").toBool(), false);
        // Open, 29 more bursts, close: not once a second.
        QCOMPARE(changed.size(), 31);
        QCOMPARE(host.recentEpisodes(), QVariantList({e}));
        for (int s = 100; s < 112; ++s)
            sample(s, false);
        QCOMPARE(closed.size(), 1);
    }

    // PL4 is touched for a second or two all day: only a minute of it is an alert.
    void briefPeakPowerIsNotAnAlert()
    {
        HostConnection host("hostA");
        QSignalSpy changed(&host, &HostConnection::activeEpisodesChanged);
        QSignalSpy closed(&host, &HostConnection::episodeClosed);
        const qint64 t0 = 1700000000000;
        auto sample = [&](qint64 s, bool on) {
            const QVariantMap m{{"type", "sample"}, {"throttling", on ? QVariantList{"Power (PL4, peak)"} : QVariantList{}}};
            host.handleLine(QJsonDocument(QJsonObject::fromVariantMap(m)).toJson(QJsonDocument::Compact), t0 + s * 1000);
        };
        for (int s = 0; s < 30; ++s)
            sample(s, s < 4);
        QVERIFY(host.activeEpisodes().isEmpty());
        QVERIFY(host.recentEpisodes().isEmpty());
        QCOMPARE(changed.size(), 0);
        QCOMPARE(closed.size(), 0);
        // Still counted in the throttle history.
        QCOMPARE(host.throttleHistory().at(0).toList(), QVariantList{"Power (PL4, peak)"});
        for (int s = 100; s <= 160; ++s)
            sample(s, true);
        QCOMPARE(host.activeEpisodes().size(), 1);
        QCOMPARE(changed.size(), 1);
        for (int s = 161; s < 172; ++s)
            sample(s, false);
        QCOMPARE(closed.size(), 1);
        QCOMPARE(closed.at(0).at(0).toMap().value("start").toDouble(), double(t0 + 100000));
        // Cut short by the link or by quitting: still not an alert.
        sample(200, true);
        host.stop();
        QCOMPARE(closed.size(), 1);
    }

    // A stored episode that overlaps a live one of the same host, kind and
    // reason is the same episode; everything else is kept, newest first.
    void liveAndStoredEpisodesMerge()
    {
        QQmlEngine engine;
        QQmlComponent component(&engine);
        component.setData("import QtQml\nimport 'qrc:/Episode.js' as E\n"
                          "QtObject { function run(live, stored) { return E.merge(live, stored).map(function (e) { return e.key }).join(' ') } }", QUrl("qrc:/t.qml"));
        std::unique_ptr<QObject> object(component.create());
        QVERIFY2(object, qPrintable(component.errorString()));
        auto e = [](const char *key, const char *host, const char *reason, double start, double end) {
            return QVariant(QVariantMap{{"key", key}, {"host", host}, {"kind", "throttle"}, {"reason", reason},
                                        {"start", start}, {"end", end}, {"active", end == 0}});
        };
        const QVariantList live{e("active", "a", "x", 500000, 0), e("ended", "a", "y", 300000, 310000)};
        const QVariantList stored{e("same-active", "a", "x", 490000, 505000), e("other-host", "b", "x", 480000, 505000),
                                  e("same-ended", "a", "y", 301000, 309000), e("near-ended", "a", "y", 280000, 290000),
                                  e("older", "a", "y", 100000, 110000), e("older2", "a", "y", 90000, 95000)};
        QVariant out;
        QVERIFY(QMetaObject::invokeMethod(object.get(), "run", Q_RETURN_ARG(QVariant, out),
                                          Q_ARG(QVariant, QVariant(live)), Q_ARG(QVariant, QVariant(stored))));
        QCOMPARE(out.toString(), QString("active other-host ended older older2"));
    }

    void peaksDoNotChurnTheList()
    {
        HostConnection host("hostA");
        QSignalSpy changed(&host, &HostConnection::activeEpisodesChanged);
        const qint64 t0 = 1700000000000;
        for (int s = 0; s < 20; ++s) {
            const QVariantMap m{{"type", "sample"}, {"throttling", QVariantList{"Thermal (GPU)"}},
                                {"gpu", QVariantMap{{"temp_c", 80 + s}, {"power_w", 100 + s}}}};
            host.handleLine(QJsonDocument(QJsonObject::fromVariantMap(m)).toJson(QJsonDocument::Compact), t0 + s * 1000);
        }
        QVERIFY2(changed.size() <= 5, qPrintable(QString::number(changed.size())));
        const QVariantMap e = host.activeEpisodes().at(0).toMap();
        QCOMPARE(e.value("category").toString(), QString("thermal"));
        QCOMPARE(e.value("severity").toString(), QString("critical"));
        QCOMPARE(e.value("end").toDouble(), 0.0);
        QVERIFY(e.value("peakGpuTemp").toDouble() >= 95);
    }

    void temperatureHasHysteresis()
    {
        HostConnection host("hostA");
        QSignalSpy closed(&host, &HostConnection::episodeClosed);
        const qint64 t0 = 1700000000000;
        auto sample = [&](qint64 s, double c) {
            const QVariantMap m{{"type", "sample"}, {"cpu", QVariantMap{{"temp_c", c}}}};
            host.handleLine(QJsonDocument(QJsonObject::fromVariantMap(m)).toJson(QJsonDocument::Compact), t0 + s * 1000);
        };
        sample(0, 92);  // under 95 with nothing open: nothing
        QVERIFY(host.activeEpisodes().isEmpty());
        sample(1, 96);
        for (int s = 2; s <= 6; ++s)
            sample(s, 92);  // still hot enough to keep it open
        for (int s = 7; s <= 15; ++s)
            sample(s, 89);
        QCOMPARE(host.activeEpisodes().size(), 1);
        QCOMPARE(host.activeEpisodes().at(0).toMap().value("bursts").toInt(), 1);
        sample(16, 89);
        QCOMPARE(closed.size(), 1);
        const QVariantMap e = closed.at(0).at(0).toMap();
        QCOMPARE(e.value("kind").toString(), QString("temp"));
        QCOMPARE(e.value("reason").toString(), QString("CPU"));
        QCOMPARE(e.value("value").toDouble(), 96.0);
        QCOMPARE(e.value("peakCpuTemp").toDouble(), 96.0);
        QCOMPARE(e.value("end").toDouble(), double(t0 + 6000));
    }

    void linkEpisodeOnlyWhenALiveHostDrops()
    {
        HostConnection host("hostA");
        QSignalSpy closed(&host, &HostConnection::episodeClosed);
        const qint64 t0 = 1700000000000;
        // A host that never came up is not an episode, however often it retries.
        host.setStatus("connecting", {}, t0);
        host.setStatus("error", "refused", t0 + 1000);
        host.setStatus("connecting", {}, t0 + 3000);
        QVERIFY(host.activeEpisodes().isEmpty());
        host.handleLine(R"j({"type":"sample","throttling":["Power (slow)"]})j", t0 + 5000);
        QCOMPARE(host.activeEpisodes().size(), 1);
        // The drop ends the throttle episode and opens one for the link.
        host.setStatus("stale", "No data", t0 + 11000);
        QCOMPARE(closed.size(), 1);
        QCOMPARE(closed.at(0).at(0).toMap().value("kind").toString(), QString("throttle"));
        QCOMPARE(host.activeEpisodes().size(), 1);
        QCOMPARE(host.activeEpisodes().at(0).toMap().value("kind").toString(), QString("link"));
        host.setStatus("error", "closed", t0 + 20000);
        host.setStatus("connecting", {}, t0 + 22000);
        host.setStatus("error", "refused", t0 + 26000);
        QCOMPARE(host.activeEpisodes().size(), 1);
        host.handleLine(R"({"type":"sample"})", t0 + 40000);
        for (int s = 41; s < 50; ++s)
            host.handleLine(R"({"type":"sample"})", t0 + s * 1000);
        QCOMPARE(closed.size(), 1);
        host.handleLine(R"({"type":"sample"})", t0 + 50000);
        QCOMPARE(closed.size(), 2);
        const QVariantMap link = closed.at(1).at(0).toMap();
        QCOMPARE(link.value("kind").toString(), QString("link"));
        QCOMPARE(link.value("severity").toString(), QString("warn"));
        QCOMPARE(link.value("start").toDouble(), double(t0 + 11000));
        QCOMPARE(link.value("end").toDouble(), double(t0 + 40000));
        QCOMPARE(link.value("bursts").toInt(), 1);
    }

    void backendGathersEpisodesAndSavesThem()
    {
        QTemporaryDir dir;
        HistoryStore store(dir.path());
        Backend backend({"hostA", "hostB"});
        backend.setHistory(&store);
        auto *a = static_cast<HostConnection *>(backend.hosts().at(0));
        auto *b = static_cast<HostConnection *>(backend.hosts().at(1));
        const qint64 t0 = QDateTime::currentMSecsSinceEpoch() - 60000;
        a->handleLine(R"({"type":"sample","memory":{"swap_used":2147483648}})", t0);
        b->handleLine(R"({"type":"sample","memory":{"total":100,"available":2}})", t0 + 1000);
        QCOMPARE(backend.activeCount(), 2);
        QCOMPARE(backend.episodes().at(0).toMap().value("host").toString(), QString("hostB"));
        a->handleLine(R"({"type":"sample"})", t0 + 20000);
        QCOMPARE(backend.activeCount(), 1);
        const QVariantList all = backend.episodes();
        QCOMPARE(all.size(), 2);
        QCOMPARE(all.at(0).toMap().value("active").toBool(), true);
        QCOMPARE(all.at(1).toMap().value("kind").toString(), QString("swap"));
        store.flush();
        const QVariantList saved = store.episodes("hostA", t0 / 1000 - 10, t0 / 1000 + 10);
        QCOMPARE(saved.size(), 1);
        QCOMPARE(saved.at(0).toMap().value("value").toDouble(), 2147483648.0);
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

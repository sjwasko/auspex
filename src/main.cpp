// halo — watch CPU, GPU, NPU, memory, disk and network on another machine,
// built for AMD APUs where the CPU and GPU share one pool of memory.

#include <QDir>
#include <QGuiApplication>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QTimer>
#include <QTextStream>
#include <QUrl>
#include <QtQml>

#include "backend.h"
#include "graphitem.h"
#include "hostconnection.h"
#include "theme.h"
#include "translator.h"

static int runCommand(const QStringList &arguments) {
    QTextStream out(stdout), err(stderr);
    const QString command = arguments.value(1);
    if (command == "agent") {
        // Lets you run the agent by hand: halo agent | ssh host python3 -u -
        out << QString::fromUtf8(HostConnection::agentScript());
        return 0;
    }
    if (command == "--version" || command == "version") {
        out << "halo 0.1.0\n";
        return 0;
    }
    out << "Usage: halo [host ...]      watch hosts (default: ~/.config/halo/hosts, else localhost)\n"
           "       halo agent           print the agent script\n"
           "       halo --version\n";
    return command == "--help" || command == "-h" || command == "help" ? 0 : 1;
}

int main(int argc, char *argv[]) {
    QStringList raw;
    for (int i = 0; i < argc; ++i)
        raw << QString::fromLocal8Bit(argv[i]);
    const QString first = raw.value(1);
    if (first == "agent" || first == "--version" || first == "version" || first == "--help" || first == "-h" || first == "help") {
        qputenv("QT_QPA_PLATFORM", "offscreen");
        QGuiApplication app(argc, argv);
        return runCommand(raw);
    }

    QGuiApplication app(argc, argv);
    app.setApplicationName("halo");
    app.setApplicationVersion("0.1.0");

    // Matches the window to halo.desktop, so the compositor (Wayland app_id)
    // and the launcher pick up the installed icon.
    app.setDesktopFileName("halo");
    app.setWindowIcon(QIcon::fromTheme("halo"));

    QQuickStyle::setStyle("Material");
    qmlRegisterType<GraphItem>("Halo", 1, 0, "Graph");

    // Installed before anything is translated, and every qsTr() binding is
    // re-evaluated when the Omarchy language changes.
    Translator translator;
    app.installTranslator(&translator);

    Theme theme;
    // Hosts typed on the command line are a one-off; only a dashboard that
    // came from the hosts file saves additions back to it.
    const QString hostsFile = QDir::homePath() + "/.config/halo/hosts";
    const bool fromFile = Backend::hostArguments(raw.mid(1)).isEmpty();
    Backend backend(Backend::loadHosts(raw.mid(1), hostsFile), fromFile ? hostsFile : QString());

    QQmlApplicationEngine engine;
    QObject::connect(&translator, &Translator::changed, &engine, &QQmlEngine::retranslate);
    engine.rootContext()->setContextProperty("translator", &translator);
    engine.rootContext()->setContextProperty("theme", &theme);
    engine.rootContext()->setContextProperty("backend", &backend);
    // HALO_SCREENSHOT=file.png renders the window after a few samples and
    // quits; used for the README and for checking layout offscreen.
    engine.rootContext()->setContextProperty("screenshotPath", qEnvironmentVariable("HALO_SCREENSHOT"));
    engine.rootContext()->setContextProperty("screenshotSize", qEnvironmentVariable("HALO_SCREENSHOT_SIZE"));
    engine.rootContext()->setContextProperty("startPage", qEnvironmentVariable("HALO_PAGE", "overview"));
    engine.load(QUrl("qrc:/Main.qml"));
    if (engine.rootObjects().isEmpty())
        return 1;

    backend.startAll();

    // Grabs the whole window, dialogs included, once a few samples are in.
    const QString screenshot = qEnvironmentVariable("HALO_SCREENSHOT");
    if (!screenshot.isEmpty()) {
        QTimer::singleShot(14000, &app, [&engine, screenshot] {
            if (auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().value(0)))
                window->grabWindow().save(screenshot);
            QCoreApplication::quit();
        });
    }
    return app.exec();
}

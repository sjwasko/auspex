// auspex — watch CPU, GPU, NPU, memory, disk and network on another machine,
// built for AMD APUs where the CPU and GPU share one pool of memory.

#include <QDateTime>
#include <QDir>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>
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

#include <memory>

#include "backend.h"
#include "diagnoser.h"
#include "graphitem.h"
#include "historystore.h"
#include "hostconnection.h"
#include "theme.h"
#include "translator.h"

// The app was called halo before it was auspex. Its hosts list and history
// move over once, the first time auspex starts, if auspex has none yet.
static void moveFromHalo() {
    const QString config = QDir::homePath() + "/.config";
    const QString data = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation);
    for (const QString &base : {config, data}) {
        if (QDir(base + "/halo").exists() && !QDir(base + "/auspex").exists())
            QDir(base).rename("halo", "auspex");
    }
}

static QString historyDir() {
    return QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation) + "/auspex";
}

// "90m", "24h", "7d" or a bare number of seconds.
static qint64 parseSpan(const QString &text) {
    static const QHash<QChar, qint64> units = {{'s', 1}, {'m', 60}, {'h', 3600}, {'d', 86400}, {'w', 604800}};
    if (text.isEmpty())
        return -1;
    const qint64 unit = units.value(text.back(), 0);
    bool ok = false;
    const qint64 n = (unit ? text.chopped(1) : text).toLongLong(&ok);
    return ok && n > 0 ? n * (unit ? unit : 1) : -1;
}

static QString option(const QStringList &arguments, const QString &name, const QString &fallback = {}) {
    const int i = arguments.indexOf(name);
    return i >= 0 && i + 1 < arguments.size() ? arguments.at(i + 1) : fallback;
}

// auspex history [--json]: the GPUs with history and how far back it goes.
// auspex export HOST [--since 24h] [--json]: CSV of one GPU, or a summary.
static int runHistory(const QStringList &arguments) {
    QTextStream out(stdout), err(stderr);
    HistoryStore store(historyDir());
    if (!store.isOpen()) {
        err << store.error() << "\n";
        return 1;
    }
    const bool json = arguments.contains("--json");
    const QVariantList gpus = store.gpus();
    if (arguments.value(1) == "history") {
        if (json) {
            out << QJsonDocument(QJsonArray::fromVariantList(gpus)).toJson(QJsonDocument::Compact) << "\n";
            return 0;
        }
        if (gpus.isEmpty())
            out << "No history yet. It is recorded while auspex or `auspex record` runs.\n";
        for (const QVariant &g : gpus) {
            const QVariantMap m = g.toMap();
            out << m.value("host").toString() << "\t" << m.value("name").toString() << "\tsince "
                << QDateTime::fromSecsSinceEpoch(m.value("first").toLongLong()).toString("yyyy-MM-dd HH:mm") << "\n";
        }
        return 0;
    }
    const QString host = arguments.value(2);
    const int gpu = host.startsWith('-') ? -1 : store.gpuFor(host);
    if (gpu < 0) {
        err << "No history for " << (host.isEmpty() ? QString("that host") : host) << ". Try: auspex history\n";
        return 1;
    }
    const qint64 span = parseSpan(option(arguments, "--since", "24h"));
    if (span < 0) {
        err << "--since takes a span like 90m, 24h or 7d.\n";
        return 1;
    }
    const qint64 now = QDateTime::currentSecsSinceEpoch();
    if (json) {
        out << QJsonDocument(QJsonObject::fromVariantMap(store.summary(gpu, now - span, now))).toJson(QJsonDocument::Compact) << "\n";
        return 0;
    }
    out << QString::fromUtf8(store.csv(gpu, now - span, now));
    return 0;
}

static int runCommand(const QStringList &arguments) {
    QTextStream out(stdout), err(stderr);
    const QString command = arguments.value(1);
    if (command == "agent") {
        // Lets you run the agent by hand: auspex agent | ssh host python3 -u -
        out << QString::fromUtf8(HostConnection::agentScript());
        return 0;
    }
    if (command == "--version" || command == "version") {
        out << "auspex " AUSPEX_VERSION "\n";
        return 0;
    }
    out << "Usage: auspex [host ...]      watch hosts (default: ~/.config/auspex/hosts, else localhost)\n"
           "       auspex agent           print the agent script\n"
           "       auspex record [host ...]  record history without a window (for a user service)\n"
           "       auspex history [--json]   list the GPUs with history\n"
           "       auspex export HOST [--since 24h] [--json]  history as CSV, or a JSON summary\n"
           "       auspex --version\n";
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
    if (first == "history" || first == "export") {
        qputenv("QT_QPA_PLATFORM", "offscreen");
        QGuiApplication app(argc, argv);
        return runHistory(raw);
    }
    if (first == "record") {
        // The window's hosts and history, with no window: samples keep
        // landing in the history file while auspex itself is closed.
        QCoreApplication app(argc, argv);
        app.setApplicationName("auspex");
        moveFromHalo();
        const QString hostsFile = QDir::homePath() + "/.config/auspex/hosts";
        const QStringList rest = raw.mid(2);
        // The store outlives the hosts, so episodes still open at exit are saved.
        HistoryStore store(historyDir());
        Backend backend(Backend::loadHosts(rest, hostsFile));
        if (!store.isOpen()) {
            QTextStream(stderr) << store.error() << "\n";
            return 1;
        }
        backend.setHistory(&store);
        backend.startAll();
        QTextStream(stdout) << "Recording " << backend.hostNames().join(", ") << " to " << store.path()
                            << (store.recording() ? "" : " (waiting: another auspex is recording)") << "\n";
        return app.exec();
    }

    QGuiApplication app(argc, argv);
    app.setApplicationName("auspex");
    app.setApplicationVersion(AUSPEX_VERSION);
    moveFromHalo();

    // Matches the window to auspex.desktop, so the compositor (Wayland app_id)
    // and the launcher pick up the installed icon.
    app.setDesktopFileName("auspex");
    app.setWindowIcon(QIcon::fromTheme("auspex"));

    QQuickStyle::setStyle("Material");
    qmlRegisterType<GraphItem>("Auspex", 1, 0, "Graph");

    // Installed before anything is translated, and every qsTr() binding is
    // re-evaluated when the Omarchy language changes.
    Translator translator;
    app.installTranslator(&translator);

    Theme theme;
    // AUSPEX_THEME=light or dark, for screenshots; not saved.
    if (qEnvironmentVariableIsSet("AUSPEX_THEME"))
        theme.setMode(qEnvironmentVariable("AUSPEX_THEME"), false);
    // Hosts typed on the command line are a one-off; only a dashboard that
    // came from the hosts file saves additions back to it.
    const QString hostsFile = QDir::homePath() + "/.config/auspex/hosts";
    const bool fromFile = Backend::hostArguments(raw.mid(1)).isEmpty();
    // AUSPEX_HISTORY_DIR points screenshots and tests at a scratch history.
    // Made before the hosts and gone after them, so open episodes are saved.
    HistoryStore history(qEnvironmentVariable("AUSPEX_HISTORY_DIR", historyDir()));
    Backend backend(Backend::loadHosts(raw.mid(1), hostsFile), fromFile ? hostsFile : QString());
    Diagnoser diagnoser;
    backend.setHistory(&history);

    QQmlApplicationEngine engine;
    QObject::connect(&translator, &Translator::changed, &engine, &QQmlEngine::retranslate);
    engine.rootContext()->setContextProperty("translator", &translator);
    engine.rootContext()->setContextProperty("theme", &theme);
    engine.rootContext()->setContextProperty("backend", &backend);
    engine.rootContext()->setContextProperty("history", &history);
    engine.rootContext()->setContextProperty("diagnoser", &diagnoser);
    // AUSPEX_SCREENSHOT=file.png renders the window after a few samples and
    // quits; used for the README and for checking layout offscreen.
    engine.rootContext()->setContextProperty("screenshotPath", qEnvironmentVariable("AUSPEX_SCREENSHOT"));
    engine.rootContext()->setContextProperty("screenshotSize", qEnvironmentVariable("AUSPEX_SCREENSHOT_SIZE"));
    engine.rootContext()->setContextProperty("startPage", qEnvironmentVariable("AUSPEX_PAGE", "overview"));
    // AUSPEX_DIALOG=add or elevate opens that dialog, for screenshots.
    engine.rootContext()->setContextProperty("startDialog", qEnvironmentVariable("AUSPEX_DIALOG"));
    // AUSPEX_RANGE=0..5 opens History on 1 h, 6 h, 24 h, 7 d, 30 d or 365 d.
    engine.rootContext()->setContextProperty("startRange", qEnvironmentVariable("AUSPEX_RANGE", "0").toInt());
    engine.load(QUrl("qrc:/Main.qml"));
    if (engine.rootObjects().isEmpty())
        return 1;

    backend.startAll();

    // Grabs the whole window, dialogs included, once a few samples are in.
    // With AUSPEX_FRAMES=N and a %1 in the path, it saves N frames a second
    // apart instead (for animations), numbered from 1.
    const QString screenshot = qEnvironmentVariable("AUSPEX_SCREENSHOT");
    if (!screenshot.isEmpty()) {
        const int frames = qBound(1, qEnvironmentVariableIntValue("AUSPEX_FRAMES"), 600);
        const int warmup = qEnvironmentVariable("AUSPEX_WARMUP_MS", "14000").toInt();
        auto *timer = new QTimer(&app);
        auto taken = std::make_shared<int>(0);
        QObject::connect(timer, &QTimer::timeout, &app, [&engine, screenshot, frames, timer, taken] {
            timer->setInterval(1000);
            auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().value(0));
            const QString path = screenshot.contains("%1")
                                     ? screenshot.arg(++*taken, 3, 10, QChar('0'))
                                     : (++*taken, screenshot);
            if (!window || !window->grabWindow().save(path)) {
                QTextStream(stderr) << "Couldn't save a screenshot to " << path
                                    << " (no renderer can grab the window here)\n";
                QCoreApplication::quit();
            }
            if (*taken >= frames)
                QCoreApplication::quit();
        });
        timer->start(warmup);
    }
    return app.exec();
}

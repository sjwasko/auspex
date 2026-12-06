// Bake-off helper, not part of the app: runs one saved context through the
// engine in $AUSPEX_AI_CONF and writes the HTML report and the report JSON.
// Usage: diagnose_cli context.json report.html
#include <QCoreApplication>
#include <QFile>
#include <QJsonDocument>
#include <QTextStream>
#include <QTimer>

#include "diagnoser.h"

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    QTextStream out(stdout);
    if (argc != 3) {
        out << "usage: diagnose_cli context.json report.html\n";
        return 2;
    }
    QFile in(argv[1]);
    if (!in.open(QIODevice::ReadOnly)) {
        out << "can't read " << argv[1] << "\n";
        return 2;
    }
    Diagnoser d;
    QObject::connect(&d, &Diagnoser::stateChanged, &app, [&] {
        if (d.busy())
            return;
        const QVariantMap r = d.report();
        out << r.value("status").toString() << " " << r.value("engine").toString() << " " << r.value("model").toString()
            << " " << r.value("latencyMs").toDouble() / 1000 << " s " << d.error() << "\n";
        QFile json(QString(argv[2]) + ".json");
        if (json.open(QIODevice::WriteOnly))
            json.write(QJsonDocument::fromVariant(r).toJson());
        const QString error = d.saveHtml(QUrl::fromLocalFile(argv[2]));
        app.exit(error.isEmpty() && r.value("status") == "done" ? 0 : 1);
    });
    const QVariantMap context = QJsonDocument::fromJson(in.readAll()).toVariant().toMap();
    QTimer::singleShot(0, &d, [&] { d.diagnose(context); });
    return app.exec();
}

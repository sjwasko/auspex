#pragma once

#include <QString>
#include <QStringList>
#include <QVariantList>

// Throttle reasons as the agents name them, each with a fixed bit for the
// history file. The bits are saved, so labels are only ever added at the end;
// a label no agent sent when this list was written shares the Other bit.
namespace Throttle {

inline const QStringList &labels() {
    static const QStringList list = {
        // AMD (gpu_metrics residency)
        "PROCHOT", "Power (sustained)", "Power (fast)", "Power (slow)", "Thermal (CPU)", "Thermal (GPU)",
        "Thermal (SoC)",
        // Jetson
        "Thermal (CV)", "Overcurrent",
        // NVIDIA (NVML)
        "Power (software cap)", "Power brake", "Thermal (software)", "Thermal (hardware)", "Hardware slowdown",
        "Application clocks", "Sync boost",
        // Intel
        "Power (PL1, sustained)", "Power (PL2, burst)", "Power (PL4, peak)", "Thermal", "Thermal (running average)",
        "Voltage regulator thermal", "Voltage regulator current",
        // Apple
        "Thermal pressure"};
    return list;
}

constexpr int OtherBit = 31;
constexpr int Bits = 32;

inline int bit(const QString &label) {
    const int i = labels().indexOf(label);
    return i >= 0 && i < OtherBit ? i : OtherBit;
}

inline QString label(int bit) {
    return bit >= 0 && bit < labels().size() && bit != OtherBit ? labels().at(bit) : QStringLiteral("Other");
}

// Heat rather than a power limit: these are worth a look; power caps under
// load are normal.
inline bool thermal(const QString &label) {
    return label.contains("thermal", Qt::CaseInsensitive) || label.contains("temperature", Qt::CaseInsensitive)
           || label == "PROCHOT";
}

inline qint64 mask(const QVariantList &reasons) {
    qint64 m = 0;
    for (const QVariant &r : reasons)
        m |= qint64(1) << bit(r.toString());
    return m;
}

inline qint64 thermalMask() {
    qint64 m = 0;
    for (const QString &l : labels())
        if (thermal(l))
            m |= qint64(1) << bit(l);
    return m;
}

inline QStringList reasons(qint64 mask) {
    QStringList out;
    for (int b = 0; b < Bits; ++b)
        if (mask & (qint64(1) << b))
            out << label(b);
    return out;
}

}  // namespace Throttle

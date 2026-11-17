#include "graphitem.h"

#include <QPainter>
#include <QPainterPath>
#include <cmath>

GraphItem::GraphItem(QQuickItem *parent) : QQuickPaintedItem(parent) {
    setAntialiasing(true);
    connect(this, &GraphItem::changed, this, [this] { update(); });
}

void GraphItem::setValues(const QVariantList &values) { m_values = values; emit changed(); }
void GraphItem::setValues2(const QVariantList &values) { m_values2 = values; emit changed(); }
void GraphItem::setMaximum(double maximum) { if (maximum > 0 && maximum != m_maximum) { m_maximum = maximum; emit changed(); } }
void GraphItem::setCapacity(int capacity) { if (capacity > 1 && capacity != m_capacity) { m_capacity = capacity; emit changed(); } }
void GraphItem::setColor(const QColor &color) { if (color != m_color) { m_color = color; emit changed(); } }
void GraphItem::setColor2(const QColor &color) { if (color != m_color2) { m_color2 = color; emit changed(); } }
void GraphItem::setGridColor(const QColor &color) { if (color != m_gridColor) { m_gridColor = color; emit changed(); } }
void GraphItem::setShowGrid(bool show) { if (show != m_showGrid) { m_showGrid = show; emit changed(); } }

// Newest value at the right edge; a NaN (a reading the host did not have)
// breaks the line rather than dropping it to zero.
QPainterPath GraphItem::linePath(const QVariantList &values, double w, double h, double *firstX) const {
    QPainterPath line;
    const int count = qMin<int>(values.size(), m_capacity);
    const double step = w / (m_capacity - 1);
    const int first = values.size() - count;
    bool drawing = false;
    *firstX = w;
    for (int i = 0; i < count; ++i) {
        const double raw = values.at(first + i).toDouble();
        if (std::isnan(raw)) {
            drawing = false;
            continue;
        }
        const double v = qBound(0.0, raw, m_maximum);
        const QPointF point(w - (count - 1 - i) * step, h - 1 - (h - 2) * v / m_maximum);
        if (!drawing) {
            line.moveTo(point);
            if (line.elementCount() == 1)
                *firstX = point.x();
            drawing = true;
        } else {
            line.lineTo(point);
        }
    }
    return line;
}

void GraphItem::paint(QPainter *painter) {
    const double w = width(), h = height();
    painter->setRenderHint(QPainter::Antialiasing);

    if (m_showGrid) {
        painter->setPen(QPen(m_gridColor, 1));
        for (int i = 1; i < 4; ++i) {
            const double y = std::round(h * i / 4.0) + 0.5;
            painter->drawLine(QPointF(0, y), QPointF(w, y));
        }
    }

    if (m_values.size() >= 2) {
        double firstX;
        const QPainterPath line = linePath(m_values, w, h, &firstX);
        QPainterPath fill = line;
        fill.lineTo(w, h);
        fill.lineTo(firstX, h);
        fill.closeSubpath();
        QLinearGradient gradient(0, 0, 0, h);
        QColor top = m_color, bottom = m_color;
        top.setAlphaF(0.35);
        bottom.setAlphaF(0.04);
        gradient.setColorAt(0, top);
        gradient.setColorAt(1, bottom);
        painter->fillPath(fill, gradient);
        painter->setPen(QPen(m_color, 1.6, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        painter->drawPath(line);
    }

    if (m_values2.size() >= 2) {
        double firstX;
        painter->setPen(QPen(m_color2, 1.4, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        painter->drawPath(linePath(m_values2, w, h, &firstX));
    }
}

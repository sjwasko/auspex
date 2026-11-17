#include "graphitem.h"

#include <QPainter>
#include <QPainterPath>
#include <cmath>

GraphItem::GraphItem(QQuickItem *parent) : QQuickPaintedItem(parent) {
    setAntialiasing(true);
    connect(this, &GraphItem::changed, this, [this] { update(); });
}

void GraphItem::setValues(const QVariantList &values) { m_values = values; emit changed(); }
void GraphItem::setMaximum(double maximum) { if (maximum > 0 && maximum != m_maximum) { m_maximum = maximum; emit changed(); } }
void GraphItem::setCapacity(int capacity) { if (capacity > 1 && capacity != m_capacity) { m_capacity = capacity; emit changed(); } }
void GraphItem::setColor(const QColor &color) { if (color != m_color) { m_color = color; emit changed(); } }
void GraphItem::setGridColor(const QColor &color) { if (color != m_gridColor) { m_gridColor = color; emit changed(); } }

void GraphItem::paint(QPainter *painter) {
    const double w = width(), h = height();
    painter->setRenderHint(QPainter::Antialiasing);

    painter->setPen(QPen(m_gridColor, 1));
    for (int i = 1; i < 4; ++i) {
        const double y = std::round(h * i / 4.0) + 0.5;
        painter->drawLine(QPointF(0, y), QPointF(w, y));
    }

    const int count = qMin<int>(m_values.size(), m_capacity);
    if (count < 2)
        return;
    const double step = w / (m_capacity - 1);
    const int first = m_values.size() - count;
    QPainterPath line;
    for (int i = 0; i < count; ++i) {
        const double v = qBound(0.0, m_values.at(first + i).toDouble(), m_maximum);
        const QPointF point(w - (count - 1 - i) * step, h - 1 - (h - 2) * v / m_maximum);
        if (i == 0)
            line.moveTo(point);
        else
            line.lineTo(point);
    }

    QPainterPath fill = line;
    fill.lineTo(w, h);
    fill.lineTo(w - (count - 1) * step, h);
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

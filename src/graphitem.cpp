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
void GraphItem::setValues3(const QVariantList &values) { m_values3 = values; emit changed(); }
void GraphItem::setColor3(const QColor &color) { if (color != m_color3) { m_color3 = color; emit changed(); } }
void GraphItem::setMaximum3(double maximum) { if (maximum > 0 && maximum != m_maximum3) { m_maximum3 = maximum; emit changed(); } }
void GraphItem::setGridColumns(int columns) { if (columns > 0 && columns != m_gridColumns) { m_gridColumns = columns; emit changed(); } }
void GraphItem::setOffset(int offset) { if (offset != m_offset) { m_offset = offset; emit changed(); } }
void GraphItem::setFrameColor(const QColor &color) { if (color != m_frameColor) { m_frameColor = color; emit changed(); } }

// Newest value at the right edge; a NaN (a reading the host did not have)
// breaks the line rather than dropping it to zero.
QPainterPath GraphItem::linePath(const QVariantList &values, double w, double h, double maximum, double *firstX) const {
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
        const double v = qBound(0.0, raw, maximum);
        const QPointF point(w - (count - 1 - i) * step, h - 1 - (h - 2) * v / maximum);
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

    if (m_showGrid && w > 0 && h > 0) {
        painter->setRenderHint(QPainter::Antialiasing, false);
        painter->setPen(QPen(m_gridColor, 1));
        // Square cells: rows follow from the column width.
        const double cell = w / m_gridColumns;
        const int rows = qMax(2, int(std::round(h / cell)));
        for (int i = 1; i < rows; ++i) {
            const double y = std::floor(h * i / rows) + 0.5;
            painter->drawLine(QPointF(0, y), QPointF(w, y));
        }
        // Vertical lines sit on sample boundaries and slide left as samples
        // arrive, like Task Manager's, so the grid itself shows time moving.
        const double step = w / (m_capacity - 1);
        const int every = qMax(1, (m_capacity - 1) / m_gridColumns);
        const int phase = m_offset % every;
        for (double x = w - phase * step; x > 0.5; x -= every * step)
            painter->drawLine(QPointF(std::floor(x) + 0.5, 0), QPointF(std::floor(x) + 0.5, h));
        painter->setRenderHint(QPainter::Antialiasing, true);
    }

    if (m_values.size() >= 2) {
        double firstX;
        const QPainterPath line = linePath(m_values, w, h, m_maximum, &firstX);
        // Each unbroken stretch of the line is filled down to the bottom on
        // its own, so a gap doesn't close the last stretch back to the first.
        QPainterPath fill;
        for (QPolygonF stretch : line.toSubpathPolygons()) {
            if (stretch.size() < 2)
                continue;
            stretch << QPointF(stretch.last().x(), h) << QPointF(stretch.first().x(), h);
            fill.addPolygon(stretch);
            fill.closeSubpath();
        }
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
        painter->drawPath(linePath(m_values2, w, h, m_maximum, &firstX));
    }

    if (m_values3.size() >= 2) {
        double firstX;
        painter->setPen(QPen(m_color3, 1.4, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        painter->drawPath(linePath(m_values3, w, h, m_maximum3, &firstX));
    }

    if (m_frameColor.alpha() > 0) {
        painter->setRenderHint(QPainter::Antialiasing, false);
        painter->setPen(QPen(m_frameColor, 1));
        painter->setBrush(Qt::NoBrush);
        painter->drawRect(QRectF(0.5, 0.5, w - 1, h - 1));
    }
}

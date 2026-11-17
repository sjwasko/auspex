#pragma once

#include <QColor>
#include <QPainterPath>
#include <QQuickPaintedItem>
#include <QVariantList>

// A scrolling history graph: newest value at the right edge, a soft fill
// under the line, and faint quarter gridlines. Painted in C++ because a
// handful of these redraw every second.
class GraphItem : public QQuickPaintedItem {
    Q_OBJECT
    Q_PROPERTY(QVariantList values READ values WRITE setValues NOTIFY changed)
    Q_PROPERTY(double maximum READ maximum WRITE setMaximum NOTIFY changed)
    Q_PROPERTY(int capacity READ capacity WRITE setCapacity NOTIFY changed)
    Q_PROPERTY(QColor color READ color WRITE setColor NOTIFY changed)
    Q_PROPERTY(QColor gridColor READ gridColor WRITE setGridColor NOTIFY changed)
    // An optional second series, drawn as a line without fill on the same scale.
    Q_PROPERTY(QVariantList values2 READ values2 WRITE setValues2 NOTIFY changed)
    Q_PROPERTY(QColor color2 READ color2 WRITE setColor2 NOTIFY changed)
    Q_PROPERTY(bool showGrid READ showGrid WRITE setShowGrid NOTIFY changed)

public:
    explicit GraphItem(QQuickItem *parent = nullptr);
    void paint(QPainter *painter) override;

    QVariantList values() const { return m_values; }
    void setValues(const QVariantList &values);
    double maximum() const { return m_maximum; }
    void setMaximum(double maximum);
    int capacity() const { return m_capacity; }
    void setCapacity(int capacity);
    QColor color() const { return m_color; }
    void setColor(const QColor &color);
    QColor gridColor() const { return m_gridColor; }
    void setGridColor(const QColor &color);
    QVariantList values2() const { return m_values2; }
    void setValues2(const QVariantList &values);
    QColor color2() const { return m_color2; }
    void setColor2(const QColor &color);
    bool showGrid() const { return m_showGrid; }
    void setShowGrid(bool show);

signals:
    void changed();

private:
    QVariantList m_values;
    double m_maximum = 100;
    int m_capacity = 120;
    QColor m_color = QColor("#56b6f7");
    QColor m_gridColor = QColor(255, 255, 255, 18);
    QVariantList m_values2;
    QColor m_color2 = QColor("#ffffff");
    bool m_showGrid = true;

    QPainterPath linePath(const QVariantList &values, double w, double h, double *firstX) const;
};

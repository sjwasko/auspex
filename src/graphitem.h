#pragma once

#include <QColor>
#include <QPainterPath>
#include <QQuickPaintedItem>
#include <QVariantList>

// A scrolling history graph in TMOG's style: newest value at the right edge,
// a soft fill under the line, and a square grid whose vertical lines scroll
// left with time. Painted in C++ because dozens of these redraw every second.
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
    // A third line on its own scale (TMOG draws temperature this way).
    Q_PROPERTY(QVariantList values3 READ values3 WRITE setValues3 NOTIFY changed)
    Q_PROPERTY(QColor color3 READ color3 WRITE setColor3 NOTIFY changed)
    Q_PROPERTY(double maximum3 READ maximum3 WRITE setMaximum3 NOTIFY changed)
    // Columns across the width; rows follow to keep the cells square.
    Q_PROPERTY(int gridColumns READ gridColumns WRITE setGridColumns NOTIFY changed)
    // The host's sample count; moves the vertical gridlines with the data.
    Q_PROPERTY(int offset READ offset WRITE setOffset NOTIFY changed)
    Q_PROPERTY(QColor frameColor READ frameColor WRITE setFrameColor NOTIFY changed)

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
    QVariantList values3() const { return m_values3; }
    void setValues3(const QVariantList &values);
    QColor color3() const { return m_color3; }
    void setColor3(const QColor &color);
    double maximum3() const { return m_maximum3; }
    void setMaximum3(double maximum);
    int gridColumns() const { return m_gridColumns; }
    void setGridColumns(int columns);
    int offset() const { return m_offset; }
    void setOffset(int offset);
    QColor frameColor() const { return m_frameColor; }
    void setFrameColor(const QColor &color);

signals:
    void changed();

private:
    QVariantList m_values;
    double m_maximum = 100;
    int m_capacity = 120;
    QColor m_color = QColor("#56b6f7");
    QColor m_gridColor = QColor(86, 182, 247, 34);
    QVariantList m_values2;
    QColor m_color2 = QColor("#ffffff");
    bool m_showGrid = true;
    QVariantList m_values3;
    QColor m_color3 = QColor("#ff8a4c");
    double m_maximum3 = 100;
    int m_gridColumns = 12;
    int m_offset = 0;
    QColor m_frameColor = Qt::transparent;

    QPainterPath linePath(const QVariantList &values, double w, double h, double maximum, double *firstX) const;
};

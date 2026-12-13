/** @fileoverview Shared overlay chrome (see overlay-chrome.hpp). */
#include "overlay-chrome.hpp"
#include "chrome-theme.hpp"
#include "platform-traits.hpp"

#include <QFont>
#include <QFontMetricsF>
#include <QString>
#include <QPainter>

#include <algorithm>

void drawChromePanel(QPainter &painter, const QRectF &bounds,
                     const ChromeTheme &theme, qreal radius) {
  painter.save();
  painter.setRenderHint(QPainter::Antialiasing);
  if (theme.shadowOffset) {
    painter.setPen(Qt::NoPen);
    painter.setBrush(theme.shadow);
    painter.drawRoundedRect(bounds.translated(theme.shadowOffset, theme.shadowOffset),
                            radius, radius);
  }
  painter.setPen(QPen(theme.panelBorder.brush(bounds), theme.outline));
  painter.setBrush(theme.surface);
  painter.drawRoundedRect(bounds, radius, radius);
  painter.restore();
}

QFont chromeFont(int pixelSize, bool bold) {
  static const QFont base = [] {
    QFont font;
    font.setFamilies({QStringLiteral("Adwaita Sans"),
                      QStringLiteral("Noto Sans")});
    return font;
  }();
  QFont font = base;
  font.setPixelSize(pixelSize);
  font.setBold(bold);
  return font;
}

QFont chromeDefaultFont() {
  QFont font;
  font.setFamilies({QStringLiteral("Adwaita Sans"),
                    QStringLiteral("Noto Sans")});
  font.setPointSize(11);
  return font;
}

QFont chromeMonoFont(int pixelSize, bool bold) {
  static const QFont base = [] {
    QFont font;
    font.setFamilies({QStringLiteral("monospace")});
    return font;
  }();
  QFont font = base;
  font.setPixelSize(pixelSize);
  font.setBold(bold);
  return font;
}

QRectF drawModeBadge(QPainter &painter, const QRect &bounds,
                     const QString &label, const QColor &accent,
                     QRectF *closeRect) {
  const QFont badgeFont = chromeFont(11, true);
  painter.setFont(badgeFont);
  const QString badge = label + QStringLiteral("  ×");
  const int badgeWidth = painter.fontMetrics().horizontalAdvance(badge) + 24;
  const QRectF badgeRect((bounds.width() - badgeWidth) / 2.0, 12, badgeWidth,
                         32);
  drawChromePanel(painter, badgeRect, chromeTheme(), 10);
  painter.setPen(accent);
  painter.drawText(badgeRect, Qt::AlignCenter, badge);
  if (closeRect) {
    // The × and a little around it, so the click that closes has a target
    // rather than a pixel.
    const qreal closeWidth =
        painter.fontMetrics().horizontalAdvance(QStringLiteral("×")) + 18;
    *closeRect = QRectF(badgeRect.right() - closeWidth, badgeRect.top(),
                        closeWidth, badgeRect.height());
  }
  return badgeRect;
}

void drawHotkeyLegend(QPainter &painter, const QRect &bounds,
                      const QVector<QPair<QString, QString>> &entries) {
  if (entries.isEmpty())
    return;
  const QFont font = chromeFont(11);
  const QFontMetricsF metrics(font);
  constexpr qreal keyGap = 10;    // between a key and what it does
  constexpr qreal marginLeft = 14;
  constexpr qreal marginBottom = 14;
  constexpr qreal rowHeight = 17;
  qreal keyWidth = 0.0;
  for (const auto &entry : entries)
    keyWidth = std::max(keyWidth,
                        metrics.horizontalAdvance(platformKeyText(entry.first)));
  painter.setFont(font);
  // Bottom-left, growing upward: entry 0 is the bottom-most row. No card, no
  // border, no dodging the pointer or anything else — the caller draws this
  // early, so real chrome painted afterward simply covers it where the two
  // overlap, and the low opacity keeps it out of the way where nothing does.
  for (int index = 0; index < entries.size(); ++index) {
    const qreal y =
        bounds.height() - marginBottom - (index + 1) * rowHeight;
    painter.setPen(chromeAlpha(chromeTheme().onScrim, 165));
    painter.drawText(QRectF(marginLeft, y, keyWidth, rowHeight - 2),
                     Qt::AlignLeft | Qt::AlignVCenter,
                     platformKeyText(entries.at(index).first));
    painter.setPen(chromeAlpha(chromeTheme().onScrim, 130));
    painter.drawText(
        QRectF(marginLeft + keyWidth + keyGap, y,
               bounds.width() - marginLeft - keyWidth - keyGap - 14,
               rowHeight - 2),
        Qt::AlignLeft | Qt::AlignVCenter,
        platformKeyText(entries.at(index).second));
  }
}

namespace {
constexpr qreal kLegendKeyGapAnchored = 8;
constexpr qreal kLegendColumnGapAnchored = 14;
constexpr qreal kLegendPaddingAnchored = 12;

struct AnchoredLegendLayout {
  int columns = 2;
  int rows = 0;
  QVector<qreal> keyWidth;
  QVector<qreal> textWidth;
  QVector<qreal> columnWidth;
  qreal width = 0;
};

QFont anchoredLegendFont() {
  QFont font = chromeFont(11);
  return font;
}

AnchoredLegendLayout measureAnchoredLegend(
    const QVector<QPair<QString, QString>> &entries, int columns) {
  const QFontMetricsF metrics{anchoredLegendFont()};
  AnchoredLegendLayout layout;
  layout.columns = columns;
  layout.rows = (entries.size() + columns - 1) / columns;
  layout.keyWidth = QVector<qreal>(columns, 0.0);
  layout.textWidth = QVector<qreal>(columns, 0.0);
  for (int index = 0; index < entries.size(); ++index) {
    const int column = std::min(index / layout.rows, columns - 1);
    layout.keyWidth[column] = std::max(
        layout.keyWidth[column],
        metrics.horizontalAdvance(platformKeyText(entries.at(index).first)));
    layout.textWidth[column] = std::max(
        layout.textWidth[column],
        metrics.horizontalAdvance(platformKeyText(entries.at(index).second)));
  }
  layout.columnWidth = QVector<qreal>(columns, 0.0);
  layout.width = 2 * kLegendPaddingAnchored;
  for (int column = 0; column < columns; ++column) {
    if (layout.keyWidth[column] <= 0 && layout.textWidth[column] <= 0)
      continue;
    layout.columnWidth[column] = layout.keyWidth[column] +
                                 kLegendKeyGapAnchored +
                                 layout.textWidth[column];
    layout.width += layout.columnWidth[column];
    if (column > 0)
      layout.width += kLegendColumnGapAnchored;
  }
  return layout;
}

AnchoredLegendLayout fitAnchoredLegend(
    const QVector<QPair<QString, QString>> &entries, qreal maxWidth) {
  AnchoredLegendLayout layout;
  for (int tryRows = 4;; ++tryRows) {
    layout = measureAnchoredLegend(
        entries, std::max(1, static_cast<int>((entries.size() + tryRows - 1) /
                                              tryRows)));
    if (layout.width <= maxWidth || layout.columns == 1)
      return layout;
  }
}
} // namespace

QSize hotkeyLegendAnchoredSize(const QVector<QPair<QString, QString>> &entries,
                               qreal maxWidth) {
  if (entries.isEmpty())
    return {};
  const AnchoredLegendLayout layout = fitAnchoredLegend(entries, maxWidth);
  return {qRound(std::min(layout.width, maxWidth)), layout.rows * 19 + 24};
}

void drawAnchoredHotkeyLegend(QPainter &painter, const QRect &bounds,
                              const QVector<QPair<QString, QString>> &entries,
                              const QRectF &anchorAbove) {
  if (entries.isEmpty())
    return;
  const QFont font = anchoredLegendFont();
  const AnchoredLegendLayout layout =
      fitAnchoredLegend(entries, bounds.width() - 28.0);
  const qreal width = std::min(layout.width, bounds.width() - 28.0);
  const qreal height = layout.rows * 19 + 24;
  // Pinned to the window's top, centered over the anchor: the windowed
  // layout reserves the room, so the guide never covers the toolbar or the
  // canvas.
  const qreal x =
      std::clamp(anchorAbove.center().x() - width / 2.0, 14.0,
                 std::max(14.0, bounds.width() - width - 14.0));
  const QRectF panel(x, 14.0, width, height);
  drawChromePanel(painter, panel, chromeTheme(), 11);
  painter.setFont(font);
  for (int index = 0; index < entries.size(); ++index) {
    const int column = std::min(index / layout.rows, layout.columns - 1);
    const int row = index % layout.rows;
    qreal cell = panel.left() + kLegendPaddingAnchored;
    for (int before = 0; before < column; ++before)
      cell += layout.columnWidth[before] + kLegendColumnGapAnchored;
    const qreal top = panel.top() + 12 + row * 19;
    painter.setPen(chromeTheme().muted);
    painter.drawText(QRectF(cell, top, layout.keyWidth[column], 18),
                     Qt::AlignLeft | Qt::AlignVCenter,
                     platformKeyText(entries.at(index).first));
    painter.setPen(chromeTheme().foreground);
    painter.drawText(QRectF(cell + layout.keyWidth[column] +
                                kLegendKeyGapAnchored,
                            top, layout.textWidth[column], 18),
                     Qt::AlignLeft | Qt::AlignVCenter,
                     platformKeyText(entries.at(index).second));
  }
}

void drawStatusPill(QPainter &painter, const QRect &bounds,
                    const QString &text) {
  if (text.isEmpty())
    return;

  const QFont font = chromeFont(13);
  painter.setFont(font);
  const int width = painter.fontMetrics().horizontalAdvance(text) + 28;
  const QRectF pill((bounds.width() - width) / 2.0, bounds.height() - 42.0,
                    width, 30);
  drawChromePanel(painter, pill, chromeTheme(), 10);
  painter.setPen(chromeTheme().foreground);
  painter.drawText(pill, Qt::AlignCenter, text);
}

void drawInstantTooltip(QPainter &painter, const QRect &bounds,
                        const QRectF &anchor, const QString &text) {
  if (text.isEmpty())
    return;
  const QString shown = platformKeyText(text);
  painter.setFont(chromeFont(12));
  const qreal width = painter.fontMetrics().horizontalAdvance(shown) + 20;
  const qreal height = 28;
  qreal x = std::clamp(anchor.center().x() - width / 2.0, 8.0,
                       std::max(8.0, bounds.width() - width - 8.0));
  qreal y = anchor.top() - height - 7;
  if (y < 6)
    y = anchor.bottom() + 7;
  const QRectF pill(x, y, width, height);
  painter.setPen(QPen(chromeTheme().tooltipBorder, 1));
  painter.setBrush(chromeTheme().tooltipBackground);
  painter.drawRoundedRect(pill, 7, 7);
  painter.setPen(chromeTheme().tooltipText);
  painter.drawText(pill, Qt::AlignCenter, shown);
}

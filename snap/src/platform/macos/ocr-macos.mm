/** @fileoverview macOS behind capture.hpp's recognizeText(): Apple Vision's
 *  accurate text recognizer, which detects the language itself. It runs on
 *  the calling thread with no main-thread dependency. A first request can
 *  take 15–25 s while Vision loads its models; later ones take tens of
 *  milliseconds, so it has no timeout. */
#include "capture.hpp"

#include <QPainter>
#include <QRectF>

#include <algorithm>
#include <cmath>
#include <utility>
#include <vector>

#import <Vision/Vision.h>

namespace {
/// Whether two lines share a row: their vertical bands overlap by at least
/// half of the shorter one.
bool sameRow(const QRectF &a, const QRectF &b) {
  const qreal overlap = std::min(a.bottom(), b.bottom()) - std::max(a.top(), b.top());
  return overlap >= 0.5 * std::min(a.height(), b.height());
}
} // namespace

/// Recognized lines (boxes in any space with y growing down) in reading
/// order: rows top to bottom, each left to right, joined by a space within a
/// row and a newline between rows. omacap-mac-tests reaches it through
/// mac-platform-smoke.hpp.
QString ocrReadingOrder(std::vector<std::pair<QRectF, QString>> lines) {
  std::ranges::sort(lines, {}, [](const auto &line) { return line.first.top(); });
  // Each row is as tall as the line that opened it, the top-most, so a tall
  // line cannot stretch one row over the next. A line joins the level row
  // whose middle is nearest its own, or opens one below the rest.
  struct Row {
    QRectF band;
    std::vector<std::pair<QRectF, QString>> lines;
  };
  std::vector<Row> rows;
  for (auto &line : lines) {
    const auto distance = [&line](const Row &row) {
      return std::abs(row.band.center().y() - line.first.center().y());
    };
    Row *row = nullptr;
    for (Row &open : rows)
      if (sameRow(open.band, line.first) && (!row || distance(open) < distance(*row)))
        row = &open;
    if (!row)
      row = &rows.emplace_back(Row{line.first, {}});
    row->lines.push_back(std::move(line));
  }
  QStringList text;
  for (Row &row : rows) {
    std::ranges::sort(row.lines, {}, [](const auto &line) { return line.first.left(); });
    QStringList words;
    for (const auto &line : row.lines)
      words << line.second;
    text << words.join(u' ');
  }
  return text.join(u'\n').trimmed();
}

QString recognizeText(const QImage &image, QString &error) {
  if (image.isNull()) {
    error = QStringLiteral("Could not prepare image for OCR");
    return {};
  }
  // Opaque, as tesseract reads a picture: transparency over white. Format_RGB32
  // is one QImage::toCGImage() takes as it is.
  QImage opaque(image.size(), QImage::Format_RGB32);
  opaque.fill(Qt::white);
  {
    QPainter painter(&opaque);
    painter.drawImage(QRect(QPoint(), image.size()), image);
  }

  @autoreleasepool {
    CGImageRef picture = opaque.toCGImage();
    if (!picture) {
      error = QStringLiteral("Could not prepare image for OCR");
      return {};
    }
    VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] init];
    request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
    request.usesLanguageCorrection = YES;
    request.automaticallyDetectsLanguage = YES;
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:picture
                                                                           options:@{}];
    NSError *failure = nil;
    const BOOL performed = [handler performRequests:@[ request ] error:&failure];
    CGImageRelease(picture);
    if (!performed) {
      error = QStringLiteral("Text recognition failed: %1")
                  .arg(QString::fromNSString(failure.localizedDescription));
      return {};
    }

    // Vision's boxes are normalized with y = 0 at the bottom; flipped here.
    std::vector<std::pair<QRectF, QString>> lines;
    for (VNRecognizedTextObservation *observation in request.results) {
      NSString *text = [observation topCandidates:1].firstObject.string;
      const CGRect box = observation.boundingBox;
      if (text.length > 0)
        lines.emplace_back(QRectF(box.origin.x, 1 - CGRectGetMaxY(box), box.size.width,
                                  box.size.height),
                           QString::fromNSString(text));
    }
    const QString text = ocrReadingOrder(std::move(lines));
    if (text.isEmpty())
      error = QStringLiteral("No text found in selection");
    return text;
  }
}

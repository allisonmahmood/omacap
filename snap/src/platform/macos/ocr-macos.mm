/** @fileoverview macOS behind capture.hpp's recognizeText(): Apple Vision's
 *  accurate text recognizer, which detects the language itself. It runs on
 *  the calling thread with no main-thread dependency. A first request can
 *  take 15–25 s while Vision loads its models; later ones take tens of
 *  milliseconds, so it has no timeout. */
#include "capture.hpp"

#include <QPainter>

#include <algorithm>
#include <vector>

#import <Vision/Vision.h>

namespace {
/// One recognized line, in Vision's normalized space (y = 0 is the bottom).
struct Line {
  CGRect box;
  QString text;
};

/// Whether two lines share a row: their vertical bands overlap by at least
/// half of the shorter one.
bool sameRow(const CGRect &a, const CGRect &b) {
  const CGFloat overlap = std::min(CGRectGetMaxY(a), CGRectGetMaxY(b)) -
                          std::max(CGRectGetMinY(a), CGRectGetMinY(b));
  return overlap >= 0.5 * std::min(a.size.height, b.size.height);
}

/// Lines in reading order: rows top to bottom, each left to right, joined
/// by a space within a row and a newline between rows.
QString readingOrder(std::vector<Line> lines) {
  std::ranges::sort(lines, [](const Line &a, const Line &b) {
    return CGRectGetMaxY(a.box) > CGRectGetMaxY(b.box);
  });
  QStringList rows;
  for (auto start = lines.begin(); start != lines.end();) {
    // A row is the top-most line left and every later one level with it.
    auto end = std::find_if(start + 1, lines.end(), [&](const Line &line) {
      return !sameRow(start->box, line.box);
    });
    std::sort(start, end, [](const Line &a, const Line &b) {
      return CGRectGetMinX(a.box) < CGRectGetMinX(b.box);
    });
    QStringList row;
    for (auto line = start; line != end; ++line)
      row << line->text;
    rows << row.join(u' ');
    start = end;
  }
  return rows.join(u'\n').trimmed();
}
} // namespace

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

    std::vector<Line> lines;
    for (VNRecognizedTextObservation *observation in request.results) {
      NSString *text = [observation topCandidates:1].firstObject.string;
      if (text.length > 0)
        lines.push_back({observation.boundingBox, QString::fromNSString(text)});
    }
    const QString text = readingOrder(std::move(lines));
    if (text.isEmpty())
      error = QStringLiteral("No text found in selection");
    return text;
  }
}

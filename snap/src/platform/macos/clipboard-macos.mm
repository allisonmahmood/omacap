/** @fileoverview macOS behind capture.hpp's clipboard. Stub until the
 *  pasteboard lands (T6). */
#include "capture.hpp"

namespace {
bool unavailable(QString &error) {
  error = QStringLiteral("The clipboard is not available on macOS yet");
  return false;
}
} // namespace

bool loadClipboardImage(QImage &image, QString &error) {
  image = {};
  return unavailable(error);
}

bool copyPngFileToClipboard(const QString &, QString &error) {
  return unavailable(error);
}

bool copyImageToClipboard(const QImage &, QString &error) {
  return unavailable(error);
}

bool copyTextToClipboard(const QString &, QString &error) {
  return unavailable(error);
}

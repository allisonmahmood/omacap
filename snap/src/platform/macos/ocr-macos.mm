/** @fileoverview macOS behind capture.hpp's recognizeText(). Stub until
 *  Vision lands (T6). */
#include "capture.hpp"

QString recognizeText(const QImage &, QString &error) {
  error = QStringLiteral("Text recognition is not available on macOS yet");
  return {};
}

/** @fileoverview toast.hpp, and capture.hpp's notifications through it.
 *  Stub until toasts land (T9): messages go to the log. */
#include "toast.hpp"

#include "capture.hpp"

#include <QtLogging>

void showToast(const QString &message, const QString &) {
  qInfo().noquote() << message;
}

QStringList captureNotificationArguments(const QString &message,
                                         const QString &imagePath) {
  // No notification program to run: what the toast shows, then what a
  // click opens.
  return imagePath.isEmpty() ? QStringList{message}
                             : QStringList{message, imagePath};
}

void sendCaptureNotification(const QString &message, const QString &imagePath) {
  // Output workers call this too; a real toast must hop to the GUI thread.
  showToast(message, imagePath);
}

/** @fileoverview macOS behind capture.hpp's monitor, pointer and pixel
 *  probes. Stub until ScreenCaptureKit lands (T5): monitors come from Qt's
 *  screens and pixels only from $OMACAP_TEST_CAPTURE. */
#include "capture.hpp"

#include <QGuiApplication>
#include <QScreen>
#include <QtEnvironmentVariables>

namespace {
bool describeScreen(const QScreen *screen, MonitorInfo &monitor, QString &error) {
  if (!screen) {
    error = QStringLiteral("No display found");
    return false;
  }
  monitor.name = screen->name();
  monitor.geometry = screen->geometry();
  monitor.scale = screen->devicePixelRatio();
  monitor.pixelSize = (QSizeF(monitor.geometry.size()) * monitor.scale).toSize();
  return true;
}
} // namespace

bool probeFocusedMonitor(MonitorInfo &monitor, QString &error) {
  return describeScreen(QGuiApplication::primaryScreen(), monitor, error);
}

bool probeMonitorAt(QPoint at, MonitorInfo &monitor, QString &error) {
  return describeScreen(QGuiApplication::screenAt(at), monitor, error);
}

std::optional<QPoint> probePointer() { return std::nullopt; }

bool captureMonitorPixels(const MonitorInfo &monitor, CaptureData &capture,
                          bool, QString &error) {
  capture.monitor = monitor;
  capture.preserveSourceResolution = false;
  const QString testCapture = qEnvironmentVariable("OMACAP_TEST_CAPTURE");
  if (testCapture.isEmpty()) {
    error = QStringLiteral("Screen capture failed: not available on macOS yet");
    return false;
  }
  if (!capture.source.load(testCapture)) {
    error = QStringLiteral("Screen capture failed: could not load test capture %1")
                .arg(testCapture);
    return false;
  }
  capture.previewSize = monitor.geometry.size();
  return true;
}

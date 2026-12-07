/** @fileoverview Hyprland's platform.hpp, platformStateRoot(),
 *  platformConfigRoot(), and the Omarchy wallpaper backdrop-assets.hpp offers. */
#include "platform.hpp"
#include "platform-traits.hpp"

#include "backdrop-assets.hpp"
#include "capture.hpp"
#include "chrome-theme.hpp"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QProcess>
#include <QScreen>
#include <QStandardPaths>
#include <QtLogging>

#include <filesystem>
#include <system_error>

namespace {
// What applicationFilePath() reads, resolved at load: Qt empties that once
// the application object tears down, and a pin's worker may still launch the
// editor then. Resolving early also predates an upgrade replacing the file.
const QString kExecutablePath = [] {
  std::error_code error;
  const std::filesystem::path executable =
      std::filesystem::read_symlink("/proc/self/exe", error);
  return error ? QString() : QFile::decodeName(executable.c_str());
}();
} // namespace

bool launchOmacap(const QStringList &arguments) {
  return !kExecutablePath.isEmpty() &&
         QProcess::startDetached(kExecutablePath, arguments);
}

QScreen *platformScreenForMonitor(const MonitorInfo &monitor) {
  // Hyprland names each output once; Qt's screens carry its names.
  for (QScreen *screen : QGuiApplication::screens())
    if (screen->name() == monitor.name)
      return screen;
  return nullptr;
}

quint32 platformDisplayId(QScreen *) { return 0; }

bool platformNeedsChooserPreparation() {
  // Window rules are Hyprland's; other Qt platforms, such as the offscreen
  // one tests use, map choosers without them. Read here, on the GUI thread:
  // the platform name dies with QGuiApplication, before quit drains workers.
  return QGuiApplication::platformName() == QStringLiteral("wayland");
}

void prepareChooserWindow() {
  // The overlay has no xdg-shell parent for its choosers. Without a rule,
  // Hyprland tiles the independent dialog and rearranges the user's windows.
  // Register before mapping, on a worker.
  QProcess process;
  process.start(QStringLiteral("hyprctl"),
                {QStringLiteral("eval"),
                 QStringLiteral("hl.window_rule({ name = \"omacap-chooser\", "
                                "match = { class = \"^omacap$\", "
                                "title = \"^(Save screenshot as|Choose a "
                                "backdrop (image|colour))$\" }, "
                                "float = true, center = true, opacity = 1 })")});
  if (!process.waitForFinished(500)) {
    process.kill();
    process.waitForFinished(500);
    qWarning("Could not configure the floating chooser window");
  } else if (process.exitStatus() != QProcess::NormalExit ||
             process.exitCode() != 0 ||
             process.readAllStandardOutput().contains("error")) {
    qWarning("Could not configure the floating chooser window");
  }
}

QString currentWallpaperPath() {
  return QFileInfo(QDir(omarchyCurrentDirectory()).filePath(QStringLiteral("background")))
      .canonicalFilePath();
}

QString platformStateRoot() {
  return QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation);
}

QString platformConfigRoot() {
  return QStandardPaths::writableLocation(QStandardPaths::ConfigLocation);
}

/** @fileoverview Hyprland's platform.hpp, platformStateRoot(), and the
 *  Omarchy wallpaper backdrop-assets.hpp offers. */
#include "platform.hpp"
#include "platform-traits.hpp"

#include "backdrop-assets.hpp"
#include "chrome-theme.hpp"

#include <QCoreApplication>
#include <QDir>
#include <QFileInfo>
#include <QProcess>
#include <QStandardPaths>

bool launchOmacap(const QStringList &arguments) {
  return QProcess::startDetached(QCoreApplication::applicationFilePath(), arguments);
}

void prepareChooserWindow() {
  // Placeholder: editor-choosers.cpp still registers the chooser's floating
  // rule with its own copy until that body moves here.
}

QString currentWallpaperPath() {
  return QFileInfo(QDir(omarchyCurrentDirectory()).filePath(QStringLiteral("background")))
      .canonicalFilePath();
}

QString platformStateRoot() {
  return QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation);
}

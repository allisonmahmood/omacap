/** @fileoverview macOS behind backdrop-assets.hpp's currentWallpaperPath().
 *  Stub until the desktop picture lands (T6): only $OMACAP_THEME_ROOT's
 *  `background`, the fixture tests give on every platform. */
#include "backdrop-assets.hpp"

#include <QDir>
#include <QFileInfo>
#include <QtEnvironmentVariables>

QString currentWallpaperPath() {
  const QString theme = qEnvironmentVariable("OMACAP_THEME_ROOT");
  return theme.isEmpty()
             ? QString()
             : QFileInfo(QDir(theme).filePath(QStringLiteral("background"))).canonicalFilePath();
}

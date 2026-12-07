/** @fileoverview Where OmaCap keeps its files on macOS: state and config in
 *  Application Support, runtime files in Caches, never ~/Library/Preferences.
 *  Also the video process's side of video-ipc.h that shared code calls: macOS
 *  has no video process. */
#include "platform-traits.hpp"

#include "video-ipc.h"

#include <QDir>
#include <QFile>
#include <QtEnvironmentVariables>

#import <Foundation/Foundation.h>

namespace {
/// The user's `directory` (Application Support, Caches), or empty.
QString userDirectory(NSSearchPathDirectory directory) {
  NSURL *url = [NSFileManager.defaultManager URLsForDirectory:directory
                                                    inDomains:NSUserDomainMask]
                   .firstObject;
  return url ? QString::fromNSString(url.path) : QString();
}
} // namespace

QString platformStateRoot() {
  // OMACAP_STATE_DIR keeps tests and checks out of the user's Library.
  const QString override = qEnvironmentVariable("OMACAP_STATE_DIR");
  return override.isEmpty() ? userDirectory(NSApplicationSupportDirectory) : override;
}

QString platformConfigRoot() { return platformStateRoot(); }

QString omacapRuntimeDir() {
  // OMACAP_RUNTIME_DIR isolates test runs from a running OmaCap. macOS has
  // no XDG_RUNTIME_DIR; Caches is per user and never backed up.
  const QString override = qEnvironmentVariable("OMACAP_RUNTIME_DIR");
  const QString dir = !override.isEmpty()
                          ? override
                          : userDirectory(NSCachesDirectory) +
                                QStringLiteral("/omacap/run");
  QDir().mkpath(dir);
  QFile::setPermissions(dir, QFileDevice::ReadOwner | QFileDevice::WriteOwner |
                                 QFileDevice::ExeOwner);
  return dir;
}

std::optional<QJsonObject> askVideoOwner(const QJsonObject &, int) {
  return std::nullopt;
}

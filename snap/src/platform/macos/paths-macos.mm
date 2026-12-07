/** @fileoverview Where OmaCap keeps its files on macOS: state and config in
 *  Application Support, runtime files in a private directory under Caches,
 *  never ~/Library/Preferences. Also the video process's side of video-ipc.h
 *  that shared code calls: macOS has no video process. */
#include "platform-traits.hpp"

#include "capture.hpp"
#include "video-ipc.h"

#include <QDir>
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
  const QString caches = userDirectory(NSCachesDirectory);
  const QString dir = !override.isEmpty() ? override
                      : caches.isEmpty()  ? QString()
                                          : caches + QStringLiteral("/omacap/run");
  // Empty, so callers fail closed, when the directory is a symlink, someone
  // else's, or cannot be made 0700.
  return ensurePrivateDirectory(dir) ? QDir::cleanPath(dir) : QString();
}

std::optional<QJsonObject> askVideoOwner(const QJsonObject &, int) {
  return std::nullopt;
}

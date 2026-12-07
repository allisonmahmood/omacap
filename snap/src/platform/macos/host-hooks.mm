/** @fileoverview macOS's platform.hpp, overlay-dismissal.hpp's
 *  dismissActiveOverlay(), and host-hooks.hpp. Stub until the in-process
 *  overlay lands (T7): no overlay to dismiss, nothing to prepare. */
#include "host-hooks.hpp"
#include "overlay-dismissal.hpp"
#include "platform.hpp"

#include <mutex>

namespace {
std::mutex launcherMutex;
OmacapLauncher installedLauncher;
} // namespace

void setOmacapLauncher(OmacapLauncher launcher) {
  const std::scoped_lock lock(launcherMutex);
  installedLauncher = std::move(launcher);
}

bool launchOmacap(const QStringList &arguments) {
  OmacapLauncher launcher;
  {
    const std::scoped_lock lock(launcherMutex);
    launcher = installedLauncher;
  }
  return launcher && launcher(arguments);
}

bool platformNeedsChooserPreparation() { return false; }

void prepareChooserWindow() {}

bool dismissActiveOverlay() { return false; }

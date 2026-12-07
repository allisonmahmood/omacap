/** @fileoverview macOS's platform.hpp and host-hooks.hpp. OmaCap.app is one
 *  resident process, so launchOmacap() hands its arguments to the app's
 *  launcher instead of starting a process, and choosers need no preparation.
 *  dismissActiveOverlay() lives with the overlay (overlay-surface-macos.mm). */
#include "host-hooks.hpp"
#include "platform.hpp"

#include <mutex>

namespace {
// Pin and editor workers launch while the app installs or clears the
// launcher on the GUI thread.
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
    // Called outside the lock: the launcher may take its time, and must not
    // hold up an app replacing it.
    const std::scoped_lock lock(launcherMutex);
    launcher = installedLauncher;
  }
  return launcher && launcher(arguments);
}

bool platformNeedsChooserPreparation() { return false; }

void prepareChooserWindow() {}

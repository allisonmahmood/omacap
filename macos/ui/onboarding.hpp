/** @fileoverview First run: getting Screen Recording granted before the
 *  first capture needs it. */
#pragma once

#include <functional>

/// Shows the first-run window, or brings it forward when it is already up.
/// `onGranted` runs once, on the GUI thread, when the window sees the
/// permission granted (screen-permission.hpp). GUI thread.
void showOnboardingWindow(std::function<void()> onGranted = {});
/// Whether the first-run window is on screen. GUI thread.
[[nodiscard]] bool isOnboardingVisible();

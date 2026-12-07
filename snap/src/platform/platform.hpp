/** @fileoverview Desktop services every platform provides. Each platform's
 *  directory under src/platform defines these; CMake links one of them. */
#pragma once

#include <QStringList>

class QScreen;
struct MonitorInfo;

/// Starts OmaCap with `arguments`: a new process on Linux, the running app on macOS. Any thread.
[[nodiscard]] bool launchOmacap(const QStringList &arguments);
/// Whether choosers need prepareChooserWindow() before they map. GUI thread only.
[[nodiscard]] bool platformNeedsChooserPreparation();
/// Before a chooser maps, when platformNeedsChooserPreparation(). Worker only.
void prepareChooserWindow();
/// The screen showing `monitor`: by name on Linux; on macOS by display ID,
/// falling back to name and geometry for a monitor no probe made. Null when
/// none does. GUI thread only.
[[nodiscard]] QScreen *platformScreenForMonitor(const MonitorInfo &monitor);

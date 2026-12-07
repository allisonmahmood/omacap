/** @fileoverview Desktop services every platform provides. Each platform's
 *  directory under src/platform defines these; CMake links one of them. */
#pragma once

#include <QStringList>

class QScreen;
struct MonitorInfo;

/// Starts OmaCap with `arguments`: a new process on Linux, the running app on
/// macOS, where a W handoff's request made off the GUI thread returns only
/// once its editor is ready to replace the one handing off. Any thread.
[[nodiscard]] bool launchOmacap(const QStringList &arguments);
/// Whether choosers need prepareChooserWindow() before they map. GUI thread only.
[[nodiscard]] bool platformNeedsChooserPreparation();
/// Before a chooser maps, when platformNeedsChooserPreparation(). Worker only.
void prepareChooserWindow();
/// The screen showing `monitor`: by name on Linux; on macOS by display ID,
/// falling back to name and geometry for a monitor no probe made. Null when
/// none does. GUI thread only.
[[nodiscard]] QScreen *platformScreenForMonitor(const MonitorInfo &monitor);
/// What tells `screen` apart from a twin of the same name, as
/// MonitorInfo::displayId carries it: macOS's display ID; 0 on Linux, whose
/// output names are unique, and for a screen that is no display. GUI thread
/// only.
[[nodiscard]] quint32 platformDisplayId(QScreen *screen);

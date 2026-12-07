/** @fileoverview Desktop services every platform provides. Each platform's
 *  directory under src/platform defines these; CMake links one of them. */
#pragma once

#include <QStringList>

/// Starts OmaCap with `arguments`: a new process on Linux, the running app on macOS. Any thread.
[[nodiscard]] bool launchOmacap(const QStringList &arguments);
/// Before every chooser maps; a platform that needs nothing returns at once. Worker only.
void prepareChooserWindow();

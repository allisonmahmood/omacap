/** @fileoverview Desktop services every platform provides. Each platform's
 *  directory under src/platform defines these; CMake links one of them. */
#pragma once

#include <QStringList>

/// Starts OmaCap with `arguments`: a new process on Linux, the running app on macOS. Any thread.
[[nodiscard]] bool launchOmacap(const QStringList &arguments);
/// Before a chooser maps over the overlay. Worker only.
void prepareChooserWindow();

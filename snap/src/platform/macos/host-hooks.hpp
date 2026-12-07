/** @fileoverview What OmaCap.app gives snap/'s macOS layer. One process
 *  runs everything, so launchOmacap() (platform.hpp) hands its arguments to
 *  the app instead of starting a process. */
#pragma once

#include <QStringList>

#include <functional>

/// Runs a command line in OmaCap.app. Called on any thread; it must move the
/// work to the GUI thread itself.
using OmacapLauncher = std::function<bool(const QStringList &arguments)>;
/// Installed once by the app at startup; launchOmacap() fails until then.
void setOmacapLauncher(OmacapLauncher launcher);

/** @fileoverview What OmaCap.app gives snap/'s macOS layer. One process
 *  runs everything, so launchOmacap() (platform.hpp) hands its arguments to
 *  the app instead of starting a process. */
#pragma once

#include <QStringList>

#include <functional>

/// Runs a command line in OmaCap.app: true once it is on its way, or, for a
/// handoff between the editors made off the GUI thread, once its editor is
/// ready to take over. Called on any thread; it must move the work to the
/// GUI thread itself.
using OmacapLauncher = std::function<bool(const QStringList &arguments)>;
/// Installs the app's launcher, replacing any earlier one; launchOmacap()
/// fails until one is installed. Any thread.
void setOmacapLauncher(OmacapLauncher launcher);

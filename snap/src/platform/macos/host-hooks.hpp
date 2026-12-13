/** @fileoverview What Turin.app gives snap/'s macOS layer. One process
 *  runs everything, so launchTurin() (platform.hpp) hands its arguments to
 *  the app instead of starting a process. */
#pragma once

#include <QStringList>

#include <functional>

/// Runs a command line in Turin.app: true once it is on its way, or, for a
/// handoff between the editors made off the GUI thread, once its editor is
/// ready to take over. Called on any thread; it must move the work to the
/// GUI thread itself.
using TurinLauncher = std::function<bool(const QStringList &arguments)>;
/// Installs the app's launcher, replacing any earlier one; launchTurin()
/// fails until one is installed. Any thread.
void setTurinLauncher(TurinLauncher launcher);

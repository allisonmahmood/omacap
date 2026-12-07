/** @fileoverview macOS's own platform checks: where OmaCap's files go and
 *  that the runtime directory fails closed, how key hints read (and that
 *  what they interpolate does not), what the command line refuses, and the
 *  system services: the clipboard, Vision's text recognition and the desktop
 *  picture, each called from a worker as the editor calls them. */
#pragma once

#include <QString>

/// Expects OMACAP_STATE_DIR and OMACAP_RUNTIME_DIR to name private test
/// directories, as mac-main.cpp sets them. Uses a private pasteboard of its
/// own; the user's clipboard is read for its change count only.
[[nodiscard]] bool runMacPlatformSmoke(QString &error);

/** @fileoverview macOS's own platform checks: where OmaCap's files go and
 *  that the runtime directory fails closed, how key hints read (and that
 *  what they interpolate does not), and what the command line refuses. */
#pragma once

#include <QString>

/// Expects OMACAP_STATE_DIR and OMACAP_RUNTIME_DIR to name private test
/// directories, as mac-main.cpp sets them.
[[nodiscard]] bool runMacPlatformSmoke(QString &error);

/** @fileoverview OmaCap's chrome in the system's light or dark appearance,
 *  where Linux follows the Omarchy theme. */
#pragma once

/// Themes the chrome after the system appearance, now and as it changes.
/// Owns the process's one initializeChromeTheme() call, so the app calls
/// this instead. GUI thread, once, after the QApplication exists; it stops
/// with the QApplication.
void startMacThemeBridge();

/** @fileoverview OmaCap's chrome in the system's light or dark appearance,
 *  where Linux follows the Omarchy theme. */
#pragma once

/// Themes the chrome after the system appearance, now and as it changes.
/// GUI thread, after the QApplication exists.
void followSystemAppearance();

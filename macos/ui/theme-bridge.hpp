/** @fileoverview Turin's chrome in the system's light or dark appearance,
 *  where Linux follows the Omarchy theme. */
#pragma once

#include <QColor>

/// Follows macOS appearance unless the user chose a fixed or custom palette.
/// Owns the process's one initializeChromeTheme() call, so the app calls
/// this instead. GUI thread, once, after the QApplication exists; it stops
/// with the QApplication. Where Turin's theme directory is not this user's
/// own private one (a link, another user's) it writes and follows nothing,
/// and the chrome keeps its built-in colours; where it stops being so while
/// Turin runs, the bridge ends and the chrome returns to them.
void startMacThemeBridge();

/// `color`, opaque and moved away from `surface` until the two stand `least`
/// to 1 apart (WCAG contrast): 3 for a border or a mark, 4.5 for text.
/// Towards white on a dark surface and black on a light one, a tenth of the
/// way at a time, so the hue holds as long as it can. A translucent surface
/// is taken over the backdrop that leaves the least contrast.
[[nodiscard]] QColor readableOn(QColor color, const QColor &surface, qreal least);

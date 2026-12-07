#pragma once

#include <QString>

#include <functional>

class QWidget;

enum class PinLifetime { Timed, Persistent };

/** Opens a detached pinned-image window in this OmaCap process without
 *  running the event loop; it shows once the desktop's pin rules are in
 *  place. The caller owns the window. Null when the image cannot be loaded or
 *  locked. If the desktop refuses the rules, the pin stays hidden and
 *  `onPrepareFailed` gets it, from the event loop: it may close() or
 *  deleteLater() the pin, but not delete it. A pin closed before its rules are
 *  in place never shows and never fails. */
[[nodiscard]] QWidget *openPinnedCapture(const QString &path, PinLifetime lifetime,
                                         std::function<void(QWidget &pin)> onPrepareFailed);

/** Runs a detached pinned-image window in this OmaCap process. */
[[nodiscard]] int runPinnedCapture(const QString &path, PinLifetime lifetime);

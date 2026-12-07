#pragma once

#include <QString>

class QWidget;

enum class PinLifetime { Timed, Persistent };

/** Opens a detached pinned-image window in this OmaCap process without
 *  running the event loop; it shows once the desktop's pin rules are in
 *  place. The caller owns the window. Null when the image cannot be loaded or
 *  locked. If the desktop refuses the rules, the event loop exits with 1. */
[[nodiscard]] QWidget *openPinnedCapture(const QString &path, PinLifetime lifetime);

/** Runs a detached pinned-image window in this OmaCap process. */
[[nodiscard]] int runPinnedCapture(const QString &path, PinLifetime lifetime);

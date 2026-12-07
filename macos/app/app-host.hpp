/** @fileoverview What OmaCap.app does with a command line once Qt is set
 *  up (main.mm). */
#pragma once

#include "capture-request.hpp"

#include <QString>

/// Runs `request` until its last window closes and returns the exit code:
/// a pin, the windowed editor on an image, or a capture.
[[nodiscard]] int runCaptureRequest(const CaptureRequest &request);

/// Renders a styled, annotated synthetic screenshot to the PNG at `path`
/// through the export path: the bundled fonts, the look, the PNG writer. Needs
/// no display. 0 once the file reads back at the layout's size with the
/// screenshot's pixels in the card; 1 with the reason on stderr otherwise.
[[nodiscard]] int runSelfCheck(const QString &path);

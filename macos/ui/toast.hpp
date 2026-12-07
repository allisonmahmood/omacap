/** @fileoverview OmaCap's notifications on macOS: a toast the app shows
 *  itself. toast.mm also defines capture.hpp's sendCaptureNotification(). */
#pragma once

#include <QString>

/// Shows `message` briefly; with `imagePath`, clicking it opens that image
/// in the editor. GUI thread only.
void showToast(const QString &message, const QString &imagePath = {});

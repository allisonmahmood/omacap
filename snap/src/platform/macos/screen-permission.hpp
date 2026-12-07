/** @fileoverview The Screen Recording permission. Without it, macOS hands
 *  OmaCap the desktop wallpaper instead of the screen. */
#pragma once

/// Whether OmaCap may capture the screen. Never prompts.
[[nodiscard]] bool screenCaptureAllowed();
/// Asks for the permission: macOS prompts once, then only System Settings
/// can grant it.
void requestScreenCapture();

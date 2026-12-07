/** @fileoverview The Screen Recording permission. Without it, macOS hands
 *  OmaCap the desktop wallpaper instead of the screen. */
#pragma once

/// Whether OmaCap may capture the screen. Never prompts. Any thread.
[[nodiscard]] bool hasScreenCapturePermission();
/// Asks for the permission: macOS prompts once, then only System Settings
/// can grant it. GUI thread.
void requestScreenCapturePermission();
/// Opens System Settings at Privacy & Security > Screen Recording. GUI
/// thread.
void openScreenCaptureSettings();
/// Warms the capture path so the first capture after it is not the slow one:
/// the app calls it at startup and when the displays change. Returns at
/// once; does nothing without the permission. GUI thread.
void prewarmScreenCapture();

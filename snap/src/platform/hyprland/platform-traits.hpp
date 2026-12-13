/** @fileoverview What Hyprland offers, as constants shared code branches on.
 *  Each platform has its own copy; the include path picks one, so the
 *  branches fold away at compile time. */
#pragma once

#include <QString>
#include <Qt>

/// Follow the live desktop theme unless the user chooses a palette.
inline constexpr bool kFollowDesktopTheme = true;
/// Recording from the picker's record mode.
inline constexpr bool kPlatformRecord = true;
/// Scroll capture (S in the picker).
inline constexpr bool kPlatformScrollCapture = true;
/// The modifier of the desktop's window chords, such as Super+W to close.
inline constexpr Qt::KeyboardModifier kPlatformWindowModifier = Qt::MetaModifier;
/// The key behind kPlatformWindowModifier; holding it arms a compositor drag.
inline constexpr Qt::Key kPlatformWindowKey = Qt::Key_Meta;
/// Key names as this platform writes them in hints and tooltips.
inline QString platformKeyText(const QString &text) { return text; }
/// Where Turin keeps state between runs (`omacap/` under it).
[[nodiscard]] QString platformStateRoot();
/// Where the user's config lives (`omacap/omacap.conf` under it).
[[nodiscard]] QString platformConfigRoot();

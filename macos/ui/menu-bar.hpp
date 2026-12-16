/** @fileoverview Turin's menu bar item: the app's only lasting UI, since
 *  it has no Dock icon (LSUIElement). The app says what each item does; the
 *  menu bar only draws them and calls back. */
#pragma once

#include <QKeySequence>
#include <QString>

#include <functional>

/// What the menu bar's items do, each called on the GUI thread.
struct MenuBarActions {
  /// Opens the picker.
  std::function<void()> onCapture;
  /// Opens the clipboard's image in the editor.
  std::function<void()> onEditClipboard;
  /// Opens `path` in the editor. The menu bar chooses it (an open panel, or
  /// an image dropped on the item).
  std::function<void(const QString &path)> onOpenFile;
  /// Shows the first-run window again (onboarding.hpp).
  std::function<void()> onOpenOnboarding;
  /// The user picked `hotkey` for capturing. False when it cannot be
  /// registered, so the menu bar keeps showing the old one.
  std::function<bool(const QKeySequence &hotkey)> onHotkeyChanged;
  std::function<bool()> canRestart;
  std::function<void(bool)> setRestarting;
  std::function<void()> onQuit;
};

/// Adds the item to the menu bar for the rest of the process, showing
/// `hotkey` as the capture shortcut. GUI thread, once.
void installMenuBar(MenuBarActions actions, const QKeySequence &hotkey);

/// Offer once on a normal launch, including the first launch after an update.
void offerOpenAtLogin();
void dismissLoginOffer();

/** @fileoverview The overlay's window role, defined per platform: a
 *  layer-shell surface on Hyprland. */
#pragma once

#include <memory>

class QScreen;
class QWidget;

/// The fullscreen surface the picker and overlay editor live on. Made only
/// by attach(); whoever holds it keeps it alive for as long as the widget.
class OverlaySurface {
public:
  /// Who gets keys: no one, the overlay when the desktop focuses it, or the
  /// overlay alone.
  enum class Keyboard { None, OnDemand, Exclusive };
  /// Gives `widget` the overlay role on `screen`, with the keyboard
  /// Exclusive, before it is first shown; null on failure.
  static std::unique_ptr<OverlaySurface> attach(QWidget &widget, QScreen *screen);
  ~OverlaySurface();
  /// Moves the surface to `screen`; takes effect the next time it is shown.
  void setScreen(QScreen *screen);
  void setKeyboard(Keyboard mode);
  [[nodiscard]] Keyboard keyboard() const;

private:
  OverlaySurface();
  struct State;
  std::unique_ptr<State> state_;
};

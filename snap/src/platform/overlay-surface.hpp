/** @fileoverview The overlay's window role, defined per platform: a
 *  layer-shell surface on Hyprland. */
#pragma once

#include <memory>

class QScreen;
class QWidget;

/// The fullscreen surface the picker and overlay editor live on.
class OverlaySurface {
public:
  enum class Keyboard { None, OnDemand, Exclusive };
  /// Gives `widget` the overlay role on `screen`; null on failure.
  static std::unique_ptr<OverlaySurface> attach(QWidget &widget, QScreen *screen);
  ~OverlaySurface();
  void setScreen(QScreen *screen);
  void setKeyboard(Keyboard mode);
  [[nodiscard]] Keyboard keyboard() const;

private:
  struct State;
  std::unique_ptr<State> state_;
};

/** @fileoverview macOS's OverlaySurface. Stub until the overlay panel lands
 *  (T7): attach() fails, so no overlay shows. */
#include "overlay-surface.hpp"

struct OverlaySurface::State {
  Keyboard keyboard = Keyboard::Exclusive;
};

OverlaySurface::OverlaySurface() : state_(std::make_unique<State>()) {}

OverlaySurface::~OverlaySurface() = default;

std::unique_ptr<OverlaySurface> OverlaySurface::attach(QWidget &, QScreen *) {
  return nullptr;
}

void OverlaySurface::setScreen(QScreen *) {}

void OverlaySurface::setKeyboard(Keyboard mode) { state_->keyboard = mode; }

OverlaySurface::Keyboard OverlaySurface::keyboard() const {
  return state_->keyboard;
}

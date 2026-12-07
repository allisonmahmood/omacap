/** @fileoverview Hyprland's OverlaySurface: a layer-shell surface. */
#include "overlay-surface.hpp"

#include <LayerShellQt/Window>

#include <QWidget>
#include <QWindow>

struct OverlaySurface::State {
  /// Owned by the widget's QWindow.
  LayerShellQt::Window *layer = nullptr;
};

OverlaySurface::OverlaySurface() : state_(std::make_unique<State>()) {}

OverlaySurface::~OverlaySurface() = default;

std::unique_ptr<OverlaySurface> OverlaySurface::attach(QWidget &widget,
                                                       QScreen *screen) {
  widget.winId();
  QWindow *window = widget.windowHandle();
  LayerShellQt::Window *layer =
      window ? LayerShellQt::Window::get(window) : nullptr;
  if (!layer)
    return nullptr;
  layer->setScope(QStringLiteral("omacap"));
  layer->setScreen(screen);
  layer->setLayer(LayerShellQt::Window::LayerOverlay);
  LayerShellQt::Window::Anchors anchors;
  anchors.setFlag(LayerShellQt::Window::AnchorTop);
  anchors.setFlag(LayerShellQt::Window::AnchorBottom);
  anchors.setFlag(LayerShellQt::Window::AnchorLeft);
  anchors.setFlag(LayerShellQt::Window::AnchorRight);
  layer->setAnchors(anchors);
  layer->setExclusiveZone(-1);
  layer->setKeyboardInteractivity(
      LayerShellQt::Window::KeyboardInteractivityExclusive);
  layer->setActivateOnShow(true);
  std::unique_ptr<OverlaySurface> surface(new OverlaySurface);
  surface->state_->layer = layer;
  return surface;
}

void OverlaySurface::setScreen(QScreen *screen) {
  state_->layer->setScreen(screen);
}

void OverlaySurface::setKeyboard(Keyboard mode) {
  switch (mode) {
  case Keyboard::None:
    state_->layer->setKeyboardInteractivity(
        LayerShellQt::Window::KeyboardInteractivityNone);
    return;
  case Keyboard::OnDemand:
    state_->layer->setKeyboardInteractivity(
        LayerShellQt::Window::KeyboardInteractivityOnDemand);
    return;
  case Keyboard::Exclusive:
    state_->layer->setKeyboardInteractivity(
        LayerShellQt::Window::KeyboardInteractivityExclusive);
    return;
  }
}

OverlaySurface::Keyboard OverlaySurface::keyboard() const {
  switch (state_->layer->keyboardInteractivity()) {
  case LayerShellQt::Window::KeyboardInteractivityNone:
    return Keyboard::None;
  case LayerShellQt::Window::KeyboardInteractivityOnDemand:
    return Keyboard::OnDemand;
  case LayerShellQt::Window::KeyboardInteractivityExclusive:
    break;
  }
  return Keyboard::Exclusive;
}

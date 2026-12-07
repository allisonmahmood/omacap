/** @fileoverview Hyprland's pin host (pin-host.hpp). */
#include "pin-host.hpp"

namespace pinhost {

// The watch's lifetime is defined here because moc's vtable for it needs the
// destructor wherever the core links.
struct PrimaryButtonWatch::State {};

PrimaryButtonWatch::PrimaryButtonWatch(QObject *parent)
    : QObject(parent), state_(std::make_unique<State>()) {}

PrimaryButtonWatch::~PrimaryButtonWatch() = default;

} // namespace pinhost

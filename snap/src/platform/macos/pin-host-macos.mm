/** @fileoverview macOS's pin-host.hpp. Stub until pins land (T8): prepare()
 *  refuses, so a pin never shows and its process ends. */
#include "pin-host.hpp"

#include <QUuid>

namespace pinhost {

void configureWindow(QWidget &) {}

QString uniqueTitle() {
  return QStringLiteral("omacap-pin %1")
      .arg(QUuid::createUuid().toString(QUuid::WithoutBraces));
}

bool prepare() { return false; }

bool adopt(const Surface &) { return false; }

QVector<Surface> surfaces() { return {}; }

QVector<Monitor> monitors() { return {}; }

std::optional<QPoint> pointer() { return std::nullopt; }

bool move(const QString &, QPoint) { return false; }

bool raise(const QString &) { return false; }

bool focus(const QString &) { return false; }

bool revealFile(const QString &, QString &error) {
  error = QStringLiteral("Show in Finder is not available yet");
  return false;
}

struct PrimaryButtonWatch::State {};

PrimaryButtonWatch::PrimaryButtonWatch(QObject *parent)
    : QObject(parent), state_(std::make_unique<State>()) {}

PrimaryButtonWatch::~PrimaryButtonWatch() = default;

void PrimaryButtonWatch::start() {}

void PrimaryButtonWatch::stop() {}

} // namespace pinhost

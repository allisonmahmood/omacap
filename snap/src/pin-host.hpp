/** @fileoverview What a pin asks of the desktop that hosts it: placement,
 *  stacking, focus and the pointer. Defined per platform under src/platform.
 *  Everything here blocks, so call it on the pin pool, except configureWindow()
 *  and uniqueTitle(). */
#pragma once

#include <QObject>
#include <QPoint>
#include <QRect>
#include <QString>
#include <QVector>

#include <memory>
#include <optional>

class QWidget;

namespace pinhost {

/// A pin window as the desktop sees it.
struct Surface {
  QString title;
  QString handle;
  QRect rect;
  bool floating = false;
  bool pinned = false;
};

struct Monitor {
  QRect geometry;
  QRect workArea;
};

void configureWindow(QWidget &pin);
[[nodiscard]] QString uniqueTitle();
/// Sets up the rules a pin needs before the first one maps.
[[nodiscard]] bool prepare();
/// Floats `pin`, keeps it on every workspace and strips its decoration.
[[nodiscard]] bool adopt(const Surface &pin);
[[nodiscard]] QVector<Surface> surfaces();
/// The monitor containing `at`, or the focused one.
[[nodiscard]] Monitor monitor(std::optional<QPoint> at = {});
[[nodiscard]] std::optional<QPoint> pointer();
[[nodiscard]] bool move(const QString &handle, QPoint topLeft);
[[nodiscard]] bool raise(const QString &handle);
[[nodiscard]] bool focus(const QString &handle);
[[nodiscard]] bool revealFile(const QString &path, QString &error);

/// Reports the primary button, which a system move hides from the window.
class PrimaryButtonWatch final : public QObject {
  Q_OBJECT
public:
  explicit PrimaryButtonWatch(QObject *parent = nullptr);
  ~PrimaryButtonWatch() override;
  void start();
  void stop();

signals:
  void changed(bool down);

private:
  struct State;
  std::unique_ptr<State> state_;
};

} // namespace pinhost

/** @fileoverview What a pin asks of the desktop that hosts it: window rules,
 *  placement, stacking, focus, the pointer and the file browser. Each
 *  platform defines it under src/platform; CMake links one.
 *
 *  Threads: configureWindow() and uniqueTitle() run on the UI thread. The
 *  other functions may block, so pin.cpp calls them on its pin pool. A
 *  PrimaryButtonWatch works on, and signals on, the thread it belongs to: the
 *  pin window's event loop. */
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

/// A pin window as the desktop sees it, in desktop coordinates.
struct Surface {
  QString title;
  /// Names this window in move(), raise() and focus().
  QString handle;
  QRect rect;
  bool floating = false;
  bool pinned = false;
};

struct Monitor {
  QRect geometry;
  /// The geometry less what panels reserve; pins are placed in it.
  QRect workArea;
  /// Where keyboard focus is; a pin opens there.
  bool focused = false;
};

/// Sets the window type and flags a pin needs, before it is first shown.
void configureWindow(QWidget &pin);
/// A title no other pin has. surfaces() reports pins under it.
[[nodiscard]] QString uniqueTitle();
/// Sets up the rules a pin needs before the first one maps.
[[nodiscard]] bool prepare();
/// Floats `pin`, keeps it on every workspace and strips its decoration.
[[nodiscard]] bool adopt(const Surface &pin);
/// Every open pin, from every OmaCap process.
[[nodiscard]] QVector<Surface> surfaces();
[[nodiscard]] QVector<Monitor> monitors();
[[nodiscard]] std::optional<QPoint> pointer();
[[nodiscard]] bool move(const QString &handle, QPoint topLeft);
[[nodiscard]] bool raise(const QString &handle);
[[nodiscard]] bool focus(const QString &handle);
/// Shows `path` in the user's file browser, or sets `error`.
[[nodiscard]] bool revealFile(const QString &path, QString &error);

/// Reports the primary button while started, which a system move hides from
/// the window. Best effort: it may report nothing.
class PrimaryButtonWatch final : public QObject {
  Q_OBJECT
public:
  explicit PrimaryButtonWatch(QObject *parent = nullptr);
  ~PrimaryButtonWatch() override;
  /// Starts watching, or starts over.
  void start();
  /// Stops watching. No `changed` follows, even for input already read.
  void stop();

signals:
  void changed(bool down);

private:
  struct State;
  std::unique_ptr<State> state_;
};

} // namespace pinhost

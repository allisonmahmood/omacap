/** @fileoverview toast.hpp, and capture.hpp's notifications through it. A
 *  toast is a small card OmaCap draws itself in the chrome's colours, near
 *  the top right of the screen the pointer is on: one at a time, a newer
 *  message taking the place of the one showing. Its panel floats over every
 *  app and Space and never activates OmaCap, so it takes no focus from the
 *  app in front.
 *
 *  Output workers send notifications too, some after main() has returned.
 *  They never touch the application: a gate, opened when the application is
 *  made and shut when it begins to go, holds the one object they may post
 *  to. The toast goes as the gate shuts: it has no parent, and must not
 *  outlive the application. Off Cocoa (the offscreen platform, as in the
 *  checks) the gate stays shut and messages go to the log. */
#include "toast.hpp"

#include "capture.hpp"
#include "chrome-theme.hpp"
#include "overlay-chrome.hpp"
#include "platform.hpp"
#include "theme-bridge.hpp"

#include <QCoreApplication>
#include <QCursor>
#include <QFontMetrics>
#include <QGuiApplication>
#include <QMouseEvent>
#include <QObject>
#include <QPainter>
#include <QPainterPath>
#include <QPen>
#include <QPointer>
#include <QScreen>
#include <QTimer>
#include <QWidget>
#include <QtLogging>

#include <algorithm>
#include <mutex>
#include <utility>

#import <AppKit/AppKit.h>

// AppKit tells the window server a panel must not activate its app only when
// NSWindowStyleMaskNonactivatingPanel is there at creation. Qt creates the
// panel without it, and adding it later leaves the panel activating.
@interface NSWindow (OmaCapToastActivation)
- (void)_setPreventsActivation:(BOOL)prevents;
@end

namespace {

/// How long a toast stays, and how much longer each character past
/// kShortMessage keeps it, up to kLongestMs: a sentence takes longer to read
/// than "Screenshot copied".
constexpr int kToastMs = 3500;
constexpr int kShortMessage = 40;
constexpr int kExtraMsPerCharacter = 45;
constexpr int kLongestMs = 8000;
/// The widest a message runs before it wraps.
constexpr int kTextWidth = 320;
/// Room around the card, inside the panel, for the shadow it paints. The
/// panel sits in the work area's corner, so it is also how far the card
/// stands from the menu bar and the screen's edge.
constexpr int kShadow = 14;
constexpr qreal kRadius = 12;
/// The least the action's words may stand out from the card: WCAG AA for
/// text. The accent itself need only pass as a mark (theme-bridge.mm).
constexpr qreal kTextContrast = 4.5;

bool onCocoa() { return QGuiApplication::platformName() == QLatin1StringView("cocoa"); }

class Toast final : public QWidget {
public:
  Toast() {
    setWindowFlags(Qt::Tool | Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint |
                   Qt::NoDropShadowWindowHint | Qt::WindowDoesNotAcceptFocus);
    setAttribute(Qt::WA_ShowWithoutActivating);
    setAttribute(Qt::WA_TranslucentBackground);
    setAttribute(Qt::WA_MacAlwaysShowToolWindow);
    setAttribute(Qt::WA_QuitOnClose, false);
    setFocusPolicy(Qt::NoFocus);
    timer_.setSingleShot(true);
    QObject::connect(&timer_, &QTimer::timeout, this, [this] { hide(); });
  }

  /// Shows `message`, in place of whatever the toast showed.
  void present(const QString &message, const QString &imagePath) {
    message_ = message;
    imagePath_ = imagePath;
    const QFontMetrics text(chromeFont(13));
    textSize_ = text.boundingRect(QRect(0, 0, kTextWidth, 4000), Qt::TextWordWrap, message_).size();
    const int action =
        imagePath_.isEmpty()
            ? 0
            : kActionGap + QFontMetrics(chromeFont(13, true)).horizontalAdvance(kAction);
    const QSize card(kPadding + kDot + kDotGap + textSize_.width() + action + kPadding,
                     std::max(40, textSize_.height() + 22));
    setFixedSize(card + QSize(2 * kShadow, 2 * kShadow));

    QScreen *screen = QGuiApplication::screenAt(QCursor::pos());
    if (!screen)
      screen = QGuiApplication::primaryScreen();
    if (screen) {
      // Under the menu bar, which the available geometry leaves out. Wholly
      // under it: macOS moves a window that reaches up behind the menu bar.
      const QRect available = screen->availableGeometry();
      move(available.right() + 1 - width(), available.top());
    }
    const int extra = std::max<int>(0, int(message_.size()) - kShortMessage) * kExtraMsPerCharacter;
    timer_.start(std::min(kToastMs + extra, kLongestMs));
    if (isVisible())
      update();
    else
      show();
  }

protected:
  void showEvent(QShowEvent *event) override {
    // Qt resets some of this when it recreates the window, so every show.
    floatPanel();
    QWidget::showEvent(event);
  }

  void paintEvent(QPaintEvent *) override {
    const ChromeTheme &theme = chromeTheme();
    QPainter painter(this);
    painter.setRenderHint(QPainter::Antialiasing);
    const QRectF card = QRectF(rect()).adjusted(kShadow, kShadow, -kShadow, -kShadow);
    QPainterPath shape;
    shape.addRoundedRect(card, kRadius, kRadius);

    // A soft shadow, falling a little below the card and kept out from
    // under it: the card is not quite opaque.
    painter.save();
    QPainterPath around;
    around.addRect(rect());
    painter.setClipPath(around.subtracted(shape));
    painter.setPen(Qt::NoPen);
    painter.setBrush(QColor(0, 0, 0, 4));
    for (int spread = kShadow - 2; spread >= 1; --spread)
      painter.drawRoundedRect(card.adjusted(-spread, 2 - spread, spread, 2 + spread),
                              kRadius + spread, kRadius + spread);
    painter.restore();

    painter.setPen(QPen(theme.inactiveBorder.brush(card), 1));
    painter.setBrush(theme.toastBackground);
    painter.drawRoundedRect(card.adjusted(0.5, 0.5, -0.5, -0.5), kRadius, kRadius);

    painter.setPen(Qt::NoPen);
    painter.setBrush(theme.accent);
    painter.drawEllipse(QRectF(card.left() + kPadding, card.center().y() - kDot / 2.0, kDot, kDot));

    const QRectF text(card.left() + kPadding + kDot + kDotGap,
                      card.center().y() - textSize_.height() / 2.0, textSize_.width(),
                      textSize_.height());
    painter.setFont(chromeFont(13));
    painter.setPen(theme.toastText);
    painter.drawText(text, Qt::TextWordWrap, message_);
    if (!imagePath_.isEmpty()) {
      painter.setFont(chromeFont(13, true));
      painter.setPen(readableOn(theme.accent, theme.toastBackground, kTextContrast));
      painter.drawText(card.adjusted(0, 0, -kPadding, 0), Qt::AlignRight | Qt::AlignVCenter,
                       kAction);
    }
  }

  void mousePressEvent(QMouseEvent *event) override {
    if (event->button() != Qt::LeftButton)
      return;
    const QString image = std::exchange(imagePath_, {});
    timer_.stop();
    hide();
    if (!image.isEmpty() && !launchOmacap({QStringLiteral("--file"), image}))
      qWarning().noquote() << QStringLiteral("Could not open %1 in the editor").arg(image);
  }

private:
  /// Floats the panel over every app, Space and full-screen app, without
  /// ever activating OmaCap.
  void floatPanel() {
    if (!onCocoa() || !internalWinId())
      return;
    NSWindow *window = ((__bridge NSView *)reinterpret_cast<void *>(internalWinId())).window;
    if (!window)
      return;
    @try {
      // Setting floatingPanel resets the level, so it comes first.
      if ([window isKindOfClass:NSPanel.class])
        ((NSPanel *)window).floatingPanel = YES;
      window.level = NSFloatingWindowLevel;
      window.styleMask |= NSWindowStyleMaskNonactivatingPanel;
      if ([window respondsToSelector:@selector(_setPreventsActivation:)])
        [window _setPreventsActivation:YES];
      // Qt gives tool windows MoveToActiveSpace; AppKit throws if it meets
      // CanJoinAllSpaces, so it goes in the same assignment that adds that.
      window.collectionBehavior =
          (window.collectionBehavior & ~(NSWindowCollectionBehaviorMoveToActiveSpace |
                                         NSWindowCollectionBehaviorFullScreenPrimary |
                                         NSWindowCollectionBehaviorFullScreenNone)) |
          NSWindowCollectionBehaviorCanJoinAllSpaces |
          NSWindowCollectionBehaviorFullScreenAuxiliary;
      window.hidesOnDeactivate = NO;
      window.opaque = NO;
      window.backgroundColor = NSColor.clearColor;
      // The card paints its own shadow, inside its rounded frame.
      window.hasShadow = NO;
      window.colorSpace = NSColorSpace.sRGBColorSpace;
    } @catch (NSException *exception) {
      qWarning("omacap: could not float the toast: %s", exception.reason.UTF8String);
    }
  }

  static constexpr int kPadding = 14;
  static constexpr int kDot = 7;
  static constexpr int kDotGap = 10;
  static constexpr int kActionGap = 18;
  /// What a click does when the toast names an image.
  static constexpr QLatin1StringView kAction{"Edit"};

  QString message_;
  QString imagePath_;
  QSize textSize_;
  QTimer timer_;
};

/// What any thread may reach without touching the application.
struct Gate {
  std::mutex mutex;
  /// Lives on the GUI thread, and runs there what is posted to it. Null
  /// before there is an application, off Cocoa, and once the application
  /// has begun to go: nothing posted then would run.
  QObject *receiver = nullptr;
};

/// Never destroyed: workers may still send after the application is gone.
Gate &gate() {
  static auto *const shared = new Gate;
  return *shared;
}

/// The one toast, made when the first is shown. It has no parent, and
/// ~QApplication destroys such a widget's window but leaves the widget, so
/// closeGate() deletes it.
QPointer<Toast> toast;

/// Whether a toast may be shown: there is an application, on Cocoa, that
/// has not begun to go.
bool gateOpen() {
  Gate &shared = gate();
  const std::scoped_lock lock(shared.mutex);
  return shared.receiver != nullptr;
}

/// Refuses toasts from now on, and deletes the one there is. Under the lock,
/// so a post in flight finishes first. GUI thread; safe to run again.
void closeGate() {
  {
    Gate &shared = gate();
    const std::scoped_lock lock(shared.mutex);
    shared.receiver = nullptr;
  }
  delete toast.data();
}

/// Runs as each application is made, on its thread, once the platform is
/// known.
void openGate() {
  if (!onCocoa())
    return;
  auto *receiver = new QObject(QCoreApplication::instance());
  // One event loop per process: once exec() returns, nothing posted would
  // run. An application that never calls exec() has no aboutToQuit, and
  // ~QApplication runs post routines first of all, so one shuts the gate
  // ahead of the event dispatcher, and deletes the toast ahead of the
  // windows, whichever way the application ends.
  QObject::connect(qApp, &QCoreApplication::aboutToQuit, receiver, closeGate);
  qAddPostRoutine(closeGate);
  Gate &shared = gate();
  const std::scoped_lock lock(shared.mutex);
  shared.receiver = receiver;
}
Q_COREAPP_STARTUP_FUNCTION(openGate)

/// Queues a toast for the GUI thread; false when nothing would show it. Any
/// thread.
bool postToast(const QString &message, const QString &imagePath) {
  Gate &shared = gate();
  // Held across the post: it keeps the receiver and the event dispatcher
  // alive, since closeGate() waits for it.
  const std::scoped_lock lock(shared.mutex);
  if (!shared.receiver)
    return false;
  QMetaObject::invokeMethod(
      shared.receiver, [message, imagePath] { showToast(message, imagePath); },
      Qt::QueuedConnection);
  return true;
}

} // namespace

void showToast(const QString &message, const QString &imagePath) {
  // Shut, a toast made now would have nothing left to delete it.
  if (!gateOpen()) {
    qInfo().noquote() << message;
    return;
  }
  if (!toast)
    toast = new Toast;
  toast->present(message, imagePath);
}

QStringList captureNotificationArguments(const QString &message, const QString &imagePath) {
  // No notification program to run: what the toast shows, then what a
  // click opens.
  return imagePath.isEmpty() ? QStringList{message} : QStringList{message, imagePath};
}

void sendCaptureNotification(const QString &message, const QString &imagePath) {
  // Nothing to show it on, or no event loop left to show it: the log has it.
  if (!postToast(message, imagePath))
    qInfo().noquote() << message;
}

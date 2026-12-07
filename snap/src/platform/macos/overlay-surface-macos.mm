/** @fileoverview macOS's OverlaySurface: the widget's own Qt window,
 *  restyled as a borderless sRGB window above the menu bar, the notch and
 *  fullscreen Spaces. Also overlay-dismissal.hpp's dismissActiveOverlay():
 *  the overlay runs in OmaCap.app's own process, so a pin reaches it
 *  directly instead of over a socket. */
#include "overlay-surface.hpp"

#include "overlay-dismissal.hpp"

#include <QCoreApplication>
#include <QEvent>
#include <QGuiApplication>
#include <QKeyEvent>
#include <QList>
#include <QObject>
#include <QPointer>
#include <QScreen>
#include <QTimer>
#include <QWidget>
#include <QWindow>

#include <functional>
#include <ranges>
#include <utility>

#import <AppKit/AppKit.h>

namespace {
/// Whether Qt draws through AppKit. The offscreen platform's window ids are
/// not views, and it has no NSApp to activate.
bool onCocoa() { return QGuiApplication::platformName() == QLatin1String("cocoa"); }

/// The NSWindow behind `widget`, once Qt has made it; nil off Cocoa.
NSWindow *nativeWindow(const QWidget *widget) {
  if (!widget || !onCocoa())
    return nil;
  const WId id = widget->internalWinId();
  return id ? ((__bridge NSView *)reinterpret_cast<void *>(id)).window : nil;
}

/// The NSScreen showing `screen`. Qt's screen geometry has its origin at the
/// primary display's top left, AppKit's at its bottom left.
NSScreen *nativeScreen(const QScreen *screen) {
  NSArray<NSScreen *> *screens = NSScreen.screens;
  if (!screen || screens.count == 0)
    return nil;
  const CGFloat primaryHeight = screens.firstObject.frame.size.height;
  for (NSScreen *candidate in screens) {
    const NSRect frame = candidate.frame;
    const QRect flipped(qRound(frame.origin.x),
                        qRound(primaryHeight - frame.origin.y - frame.size.height),
                        qRound(frame.size.width), qRound(frame.size.height));
    if (flipped == screen->geometry())
      return candidate;
  }
  return nil;
}

/// Every attached overlay still alive, newest last. GUI thread.
QList<QPointer<QWidget>> &liveOverlays() {
  static QList<QPointer<QWidget>> overlays;
  return overlays;
}

/// Restyles the window after Qt shows it: Qt's Cocoa plugin sets the level
/// and collection behavior from the widget's flags as it orders the window
/// in, over ours.
class ShowWatcher final : public QObject {
public:
  explicit ShowWatcher(std::function<void()> refresh) : refresh_(std::move(refresh)) {}

  bool eventFilter(QObject *watched, QEvent *event) override {
    // QShowEvent arrives before the native window is ordered in.
    if (event->type() == QEvent::Show)
      QTimer::singleShot(0, this, refresh_);
    return QObject::eventFilter(watched, event);
  }

private:
  std::function<void()> refresh_;
};
} // namespace

struct OverlaySurface::State {
  /// Every attached surface still alive, oldest first. GUI thread.
  static QList<const State *> &all() {
    static QList<const State *> states;
    return states;
  }

  QPointer<QWidget> widget;
  QPointer<QScreen> screen;
  Keyboard keyboard = Keyboard::Exclusive;
  /// The app in front when the first of a run of overlays opened, which gets
  /// the keyboard back when the last of them goes.
  NSRunningApplication *previous = nil;
  /// Declared last, so it goes first: its callbacks reach into this state.
  std::unique_ptr<ShowWatcher> watcher;

  /// Gives the window the overlay's role. Idempotent, so it runs whenever Qt
  /// may have changed the window.
  void restyle() const {
    NSWindow *window = nativeWindow(widget);
    if (!window)
      return;
    window.opaque = NO;
    window.backgroundColor = NSColor.clearColor;
    window.hasShadow = NO;
    window.hidesOnDeactivate = NO;
    window.animationBehavior = NSWindowAnimationBehaviorNone;
    // Frozen captures are sRGB; a Display P3 window would shift their colors.
    window.colorSpace = NSColorSpace.sRGBColorSpace;
    // MoveToActiveSpace with CanJoinAllSpaces throws
    // NSInternalInconsistencyException, so it goes first, with the other
    // behaviors that contradict these.
    NSWindowCollectionBehavior behavior =
        window.collectionBehavior &
        ~(NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorManaged |
          NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorFullScreenPrimary |
          NSWindowCollectionBehaviorFullScreenNone);
    behavior |= NSWindowCollectionBehaviorCanJoinAllSpaces |
                NSWindowCollectionBehaviorFullScreenAuxiliary |
                NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
    if (window.collectionBehavior != behavior)
      window.collectionBehavior = behavior;
    // Setting floatingPanel resets the level, so it goes before it.
    if ([window isKindOfClass:NSPanel.class])
      ((NSPanel *)window).floatingPanel = YES;
    // The screen saver level covers the menu bar and the notch. A chooser
    // (Keyboard::None) has to come up above the overlay.
    window.level = keyboard == Keyboard::None ? NSNormalWindowLevel : NSScreenSaverWindowLevel;
    if (NSScreen *target = nativeScreen(screen); target && !NSEqualRects(window.frame, target.frame))
      [window setFrame:target.frame display:NO];
  }

  /// Hands the visible overlay the keyboard as `keyboard` says.
  void present() const {
    NSWindow *window = nativeWindow(widget);
    if (!window || !widget->isVisible())
      return;
    switch (keyboard) {
    case Keyboard::Exclusive:
      // OmaCap is a menu bar app that is rarely in front: without
      // activating, the picker's keys would go to the app underneath.
      [NSApp activate];
      [window makeKeyAndOrderFront:nil];
      return;
    case Keyboard::OnDemand:
      [window orderFrontRegardless];
      return;
    case Keyboard::None:
      // A chooser of OmaCap's takes the keyboard next. Ordered out and back
      // in, the overlay stops being key now, while OmaCap stays the active
      // app: Qt makes the chooser key but never activates the app for it.
      if (window.isKeyWindow) {
        [window orderOut:nil];
        [window orderFrontRegardless];
      }
      return;
    }
  }

  /// Gives the keyboard back to the app the overlay took it from, unless
  /// the user has moved on or something of OmaCap's took over.
  void handBack() const {
    if (!previous || previous.terminated || !onCocoa() || !NSApp.active)
      return;
    // A windowed editor (the app is in the Dock and ⌘-Tab while one is up)
    // or another overlay keeps it.
    if (NSApp.activationPolicy == NSApplicationActivationPolicyRegular)
      return;
    for (const State *other : std::as_const(all()))
      if (other != this && other->widget && other->widget->isVisible())
        return;
    [NSApp yieldActivationToApplication:previous];
    [previous activateWithOptions:0];
  }
};

OverlaySurface::OverlaySurface() : state_(std::make_unique<State>()) {}

OverlaySurface::~OverlaySurface() {
  // Usually the widget has gone already, leaving its entry null.
  const QWidget *widget = state_->widget;
  liveOverlays().removeIf([widget](const QPointer<QWidget> &overlay) {
    return overlay.isNull() || overlay == widget;
  });
  State::all().removeOne(state_.get());
  state_->handBack();
}

std::unique_ptr<OverlaySurface> OverlaySurface::attach(QWidget &widget, QScreen *screen) {
  if (!widget.isWindow())
    return nullptr;
  // Before the native window exists: changing flags afterwards recreates it.
  if (!widget.windowFlags().testFlag(Qt::FramelessWindowHint))
    widget.setWindowFlag(Qt::FramelessWindowHint);
  widget.winId();
  QWindow *window = widget.windowHandle();
  if (!window)
    return nullptr;
  std::unique_ptr<OverlaySurface> surface(new OverlaySurface);
  State &state = *surface->state_;
  state.widget = &widget;
  if (onCocoa()) {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (front && ![front isEqual:NSRunningApplication.currentApplication]) {
      state.previous = front;
    } else {
      // OmaCap is in front because an overlay this one replaces took the
      // keyboard: the app that overlay took it from gets it back from this.
      for (const State *other : std::as_const(State::all()) | std::views::reverse)
        if (other->previous) {
          state.previous = other->previous;
          break;
        }
    }
  }
  const auto refresh = [&state] {
    state.restyle();
    state.present();
  };
  state.watcher = std::make_unique<ShowWatcher>(refresh);
  widget.installEventFilter(state.watcher.get());
  // After the native window is ordered in: the Show event comes before it.
  QObject::connect(window, &QWindow::visibleChanged, state.watcher.get(),
                   [refresh](bool visible) {
                     if (visible)
                       refresh();
                   });
  QObject::connect(window, &QWindow::screenChanged, state.watcher.get(),
                   [&state] { state.restyle(); });
  surface->setScreen(screen ? screen : widget.screen());
  liveOverlays().append(&widget);
  State::all().append(&state);
  return surface;
}

void OverlaySurface::setScreen(QScreen *screen) {
  state_->screen = screen;
  QWidget *widget = state_->widget;
  if (!widget || !screen)
    return;
  if (QWindow *window = widget->windowHandle())
    window->setScreen(screen);
  widget->setGeometry(screen->geometry());
  state_->restyle();
}

void OverlaySurface::setKeyboard(Keyboard mode) {
  state_->keyboard = mode;
  state_->restyle();
  // A hidden overlay takes the keyboard as it shows (the watcher), not now:
  // ordering it in here would show it behind Qt's back.
  state_->present();
}

OverlaySurface::Keyboard OverlaySurface::keyboard() const { return state_->keyboard; }

bool dismissActiveOverlay() {
  QPointer<QWidget> target;
  for (const QPointer<QWidget> &overlay : std::as_const(liveOverlays()))
    if (overlay && overlay->isVisible())
      target = overlay;
  if (!target)
    return false;
  // The same as Escape in the overlay, as Linux's close socket asks. Requests
  // already queued coalesce, so one key cannot cancel a selection drag and
  // then dismiss the overlay as a second Escape would.
  static bool queued = false;
  if (!queued) {
    queued = true;
    QTimer::singleShot(0, QCoreApplication::instance(), [target] {
      queued = false;
      if (!target || !target->isVisible())
        return;
      QKeyEvent escape(QEvent::KeyPress, Qt::Key_Escape, Qt::NoModifier);
      QCoreApplication::sendEvent(target, &escape);
    });
  }
  return true;
}

/** @fileoverview macOS's OverlaySurface: the widget's own Qt window,
 *  restyled as a borderless sRGB window above the menu bar, the notch and
 *  fullscreen Spaces. Also overlay-dismissal.hpp's dismissActiveOverlay():
 *  the overlay runs in OmaCap.app's own process, so a pin reaches it
 *  directly instead of over a socket.
 *
 *  Since macOS 14, activating an app is a request the system may turn down,
 *  as it can for a menu bar app like OmaCap, and a window of an app that is
 *  not active never becomes key: Escape and every other key went to the app
 *  underneath. So the overlay is a panel that does not activate its app, as
 *  the pins are, and takes the keyboard whether or not OmaCap activates, as
 *  does each chooser it hands the keyboard to. Qt 6.12 delivers pointer
 *  motion, enter, leave and cursor updates only to the active app, so both
 *  hover as the pins do meanwhile (inactive-hover.hpp). OmaCap still asks to
 *  activate when the overlay shows, is clicked or opens a chooser. */
#include "overlay-surface.hpp"

#include "inactive-hover.hpp"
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

// AppKit tells the window server a panel must not activate its app only when
// NSWindowStyleMaskNonactivatingPanel is there at creation. Qt creates the
// panel without it, and adding it later leaves the panel activating
// (pin-host-macos.mm does the same).
@interface NSWindow (OmaCapOverlayActivation)
- (void)_setPreventsActivation:(BOOL)prevents;
@end

namespace {
/// Whether Qt draws through AppKit. The offscreen platform's window ids are
/// not views, and it has no NSApp to activate.
bool onCocoa() { return QGuiApplication::platformName() == QLatin1String("cocoa"); }

/// Qt's view for `widget`, once Qt has made it; nil off Cocoa.
NSView *nativeView(const QWidget *widget) {
  if (!widget || !onCocoa())
    return nil;
  const WId id = widget->internalWinId();
  return id ? (__bridge NSView *)reinterpret_cast<void *>(id) : nil;
}

/// The NSWindow behind `widget`, once Qt has made it; nil off Cocoa.
NSWindow *nativeWindow(const QWidget *widget) { return nativeView(widget).window; }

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

/// Watches the widget and its window. Restyles the window after Qt shows it:
/// Qt's Cocoa plugin sets the level and collection behavior from the
/// widget's flags as it orders the window in, over ours. And asks again to
/// activate OmaCap when the user clicks the overlay while it is inactive,
/// which a click on a non-activating panel does not do by itself.
class Watcher final : public QObject {
public:
  explicit Watcher(std::function<void()> refresh) : refresh_(std::move(refresh)) {}

  bool eventFilter(QObject *watched, QEvent *event) override {
    // The widget's QShowEvent arrives before the native window is ordered in.
    if (event->type() == QEvent::Show && watched->isWidgetType())
      QTimer::singleShot(0, this, refresh_);
    // The window's, whichever widget the click is for. Not keys: Escape
    // closes the overlay, and an activation landing after it would leave
    // OmaCap in front with nothing to type into.
    else if (event->type() == QEvent::MouseButtonPress && onCocoa() && !NSApp.active)
      [NSApp activate];
    return QObject::eventFilter(watched, event);
  }

private:
  std::function<void()> refresh_;
};

/// Gives a dialog of OmaCap's the keyboard, as present() gives the overlay
/// it: Qt makes a dialog with no parent an NSPanel (openChooser() keeps it
/// from being a sheet), which, made non-activating, is key whether or not
/// macOS lets OmaCap activate. Once Qt has ordered it in.
void presentChooser(QWidget &dialog) {
  NSView *view = nativeView(&dialog);
  NSWindow *window = view.window;
  if (!window.visible)
    return;
  if ([window isKindOfClass:NSPanel.class])
    window.styleMask |= NSWindowStyleMaskNonactivatingPanel;
  if ([window respondsToSelector:@selector(_setPreventsActivation:)])
    [window _setPreventsActivation:YES];
  hoverWhileInactive(dialog);
  // In front even while OmaCap is inactive, which orderFront: is not.
  [window orderFrontRegardless];
  [window makeFirstResponder:view];
  [window makeKeyWindow];
}

/// While an overlay has handed the keyboard to a chooser (Keyboard::None),
/// presents each dialog of OmaCap's as it shows: Save As and the backdrop's
/// colour and image. Asks again to activate OmaCap when the user clicks one,
/// as Watcher does for the overlay: a native alert a chooser opens in turn,
/// such as Save As asking before it replaces a file, takes the keyboard only
/// once OmaCap is active. Qt shows that question natively whatever the file
/// dialog's DontUseNativeDialog, so it never reaches this filter. Filters the
/// application.
class ChooserWatch final : public QObject {
public:
  bool eventFilter(QObject *watched, QEvent *event) override {
    if (event->type() == QEvent::Show && watched->isWidgetType()) {
      auto *widget = static_cast<QWidget *>(watched);
      // A sheet too: QDialog::open() makes one of a dialog not already
      // window modal. The Show event comes before Qt orders it in.
      const Qt::WindowType type = widget->windowType();
      if (widget->isWindow() && (type == Qt::Dialog || type == Qt::Sheet))
        QTimer::singleShot(0, this, [dialog = QPointer<QWidget>(widget)] {
          if (dialog)
            presentChooser(*dialog);
        });
    } else if (event->type() == QEvent::MouseButtonPress && !NSApp.active) {
      [NSApp activate];
    }
    return QObject::eventFilter(watched, event);
  }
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
  /// Present while the keyboard is None, on Cocoa.
  std::unique_ptr<ChooserWatch> choosers;
  /// Declared last, so it goes first: its callbacks reach into this state.
  std::unique_ptr<Watcher> watcher;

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
    if ([window isKindOfClass:NSPanel.class] &&
        !(window.styleMask & NSWindowStyleMaskNonactivatingPanel))
      window.styleMask |= NSWindowStyleMaskNonactivatingPanel;
    if ([window respondsToSelector:@selector(_setPreventsActivation:)])
      [window _setPreventsActivation:YES];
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
    hoverWhileInactive(*widget);
  }

  /// Hands the visible overlay the keyboard as `keyboard` says.
  void present() const {
    NSView *view = nativeView(widget);
    NSWindow *window = view.window;
    if (!window || !widget->isVisible())
      return;
    switch (keyboard) {
    case Keyboard::Exclusive:
      // Key whether or not macOS lets OmaCap activate (the file comment), as
      // pinhost::focus() does. Qt makes its view the first responder only in
      // activateWindow(); without that, a key reaches the window itself,
      // which drops it.
      [NSApp activate];
      [window makeFirstResponder:view];
      [window makeKeyAndOrderFront:nil];
      return;
    case Keyboard::OnDemand:
      [window orderFrontRegardless];
      return;
    case Keyboard::None:
      // A chooser of OmaCap's takes the keyboard next (ChooserWatch), whether
      // or not OmaCap activates. The user just asked for it, so ask now.
      // Ordered out and back in, the overlay stops being key now.
      [NSApp activate];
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
  // A tool window is an NSPanel, the kind that can be key without OmaCap
  // being the active app.
  const Qt::WindowFlags flags = widget.windowFlags() | Qt::Tool | Qt::FramelessWindowHint;
  if (widget.windowFlags() != flags)
    widget.setWindowFlags(flags);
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
  state.watcher = std::make_unique<Watcher>(refresh);
  widget.installEventFilter(state.watcher.get());
  window->installEventFilter(state.watcher.get());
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
  State &state = *state_;
  state.keyboard = mode;
  // Before the chooser shows: openChooser() opens it after this.
  if (mode != Keyboard::None || !onCocoa()) {
    state.choosers.reset();
  } else if (!state.choosers) {
    state.choosers = std::make_unique<ChooserWatch>();
    QCoreApplication::instance()->installEventFilter(state.choosers.get());
  }
  state.restyle();
  // A hidden overlay takes the keyboard as it shows (the watcher), not now:
  // ordering it in here would show it behind Qt's back.
  state.present();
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

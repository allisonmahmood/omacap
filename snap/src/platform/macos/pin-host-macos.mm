/** @fileoverview macOS's pin-host.hpp. There is no compositor to ask, so
 *  this file is the desktop pin.cpp talks to: each pin is a floating,
 *  non-activating NSPanel (Qt::Tool) set up when it shows, and an in-process
 *  registry keeps what pin.cpp's workers ask about (titles, handles,
 *  geometry, the screens) behind a mutex, refreshed from the GUI thread.
 *  Workers never wait on the GUI thread: anything that touches a window is
 *  posted to it, and refused once the event loop has ended or the
 *  application has begun to go.
 *
 *  surfaces() reports this process's pins only. Until OmaCap.app runs every
 *  request in one process (T7), a pin in another OmaCap process is not seen.
 *
 *  Qt 6.12 drops enter, move and leave from its tracking area unless
 *  NSApp.isActive, and an accessory app whose panels never activate it is
 *  almost never active. A tracking area of our own delivers them to the pin
 *  while the app is inactive, so hovering a preview shows its buttons and
 *  tooltips and holds its countdown without a click. Qt still enters the
 *  pin under the pointer when OmaCap activates and leaves it when OmaCap
 *  resigns; a gate on the pin's window reconciles the two. */
#include "pin-host.hpp"

#include <QCoreApplication>
#include <QEnterEvent>
#include <QEvent>
#include <QFileInfo>
#include <QGuiApplication>
#include <QHash>
#include <QMouseEvent>
#include <QPointer>
#include <QScreen>
#include <QTimer>
#include <QWidget>
#include <QWindow>
#include <QtMath>

#include <algorithm>
#include <atomic>
#include <mutex>
#include <utility>

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>

// AppKit tells the window server a panel must not activate its app only when
// NSWindowStyleMaskNonactivatingPanel is there at creation. Qt creates the
// panel without it, and adding it later leaves the panel activating.
@interface NSWindow (OmaCapPinActivation)
- (void)_setPreventsActivation:(BOOL)prevents;
@end

namespace {

/// The buttons held right now, as Qt names them.
Qt::MouseButtons pressedButtons() {
  const NSUInteger pressed = NSEvent.pressedMouseButtons;
  Qt::MouseButtons buttons;
  buttons.setFlag(Qt::LeftButton, pressed & (1 << 0));
  buttons.setFlag(Qt::RightButton, pressed & (1 << 1));
  buttons.setFlag(Qt::MiddleButton, pressed & (1 << 2));
  return buttons;
}

} // namespace

/// Hover for one pin while OmaCap is not the active app. While it is, Qt's
/// own tracking area delivers the same events and this stays quiet.
@interface OmaCapPinHover : NSObject
- (instancetype)initWithPin:(QWidget *)pin view:(NSView *)view;
@end

@implementation OmaCapPinHover {
  QPointer<QWidget> _pin;
  __weak NSView *_view;
}

- (instancetype)initWithPin:(QWidget *)pin view:(NSView *)view {
  if ((self = [super init])) {
    _pin = pin;
    _view = view;
  }
  return self;
}

- (void)mouseEntered:(NSEvent *)event {
  if (!NSApp.isActive)
    [self send:QEvent::Enter event:event];
}

- (void)mouseMoved:(NSEvent *)event {
  if (NSApp.isActive)
    return;
  // A pin that maps under the pointer is never entered, only moved over.
  if (_pin && !_pin->underMouse())
    [self send:QEvent::Enter event:event];
  [self send:QEvent::MouseMove event:event];
}

- (void)mouseExited:(NSEvent *)event {
  if (!NSApp.isActive)
    [self send:QEvent::Leave event:event];
}

/// Sends hover to the pin's window, where Qt's own tracking area sends it:
/// the window's gate drops a duplicate enter or leave, and the window hands
/// the pin a spontaneous move, which is what starts Qt's tooltip timer.
- (void)send:(QEvent::Type)type event:(NSEvent *)event {
  QWidget *pin = _pin.data();
  NSView *view = _view;
  QWindow *window = pin ? pin->windowHandle() : nullptr;
  if (!window || !view.window || !pin->isVisible() || NSIsEmptyRect(view.bounds))
    return;
  if (type == QEvent::Leave) {
    QEvent leave(QEvent::Leave);
    QCoreApplication::sendEvent(window, &leave);
    return;
  }
  // A windowless event carries its location in screen space.
  const NSPoint screen = event.window
                             ? [event.window convertPointToScreen:event.locationInWindow]
                             : event.locationInWindow;
  const NSPoint at = [view convertPoint:[view.window convertPointFromScreen:screen] fromView:nil];
  // The view is in AppKit points and the window in Qt's, which differ by
  // QT_SCALE_FACTOR; Qt maps the global point itself, as for its own input.
  const qreal scale = window->width() / NSWidth(view.bounds);
  const QPointF local(at.x * scale, (view.isFlipped ? at.y : NSHeight(view.bounds) - at.y) * scale);
  const QPointF global = window->mapToGlobal(local);
  if (type == QEvent::Enter) {
    QEnterEvent enter(local, local, global);
    QCoreApplication::sendEvent(window, &enter);
  } else {
    QMouseEvent move(QEvent::MouseMove, local, local, global, Qt::NoButton, pressedButtons(),
                     QGuiApplication::queryKeyboardModifiers());
    QCoreApplication::sendEvent(window, &move);
  }
}
@end

namespace pinhost {

namespace {

constexpr int kButtonPollMs = 30;

bool usesCocoa() { return QGuiApplication::platformName() == QLatin1StringView("cocoa"); }

/// The pin's Cocoa view, once Qt has created it; nil before, or offscreen.
NSView *pinView(const QWidget &pin) {
  if (!usesCocoa() || !pin.internalWinId())
    return nil;
  return (__bridge NSView *)reinterpret_cast<void *>(pin.internalWinId());
}

/// The pointer rests on the pin's panel: a click there would hit it, not a
/// window above it.
bool pointerOn(const QWidget &pin) {
  NSWindow *window = pinView(pin).window;
  return window.visible && [NSWindow windowNumberAtPoint:NSEvent.mouseLocation
                                 belowWindowWithWindowNumber:0] == window.windowNumber;
}

/// Filters a pin's window, ahead of Qt's dispatch to the pin, so the pin
/// hears one enter per leave. Qt enters the pin under the pointer when
/// OmaCap activates and leaves it when OmaCap resigns, around the hover
/// OmaCapPinHover delivers while OmaCap is inactive. An enter while the pin
/// is under the mouse is a duplicate, and so is a leave while it is not. A
/// leave while the pointer still rests on the pin comes from a resign, not
/// the pointer: it would hide the controls under the pointer, so it is
/// dropped too. That holds whether or not OmaCap is active again by the
/// time Qt delivers it.
class HoverGate final : public QObject {
public:
  /// Owned by `window`, which the pin owns.
  HoverGate(QWidget &pin, QWindow &window) : QObject(&window), pin_(pin) {}

protected:
  bool eventFilter(QObject *, QEvent *event) override {
    // WA_UnderMouse follows the enters and leaves the pin itself has had.
    switch (event->type()) {
    case QEvent::Enter:
      return pin_.underMouse();
    case QEvent::Leave:
      return !pin_.underMouse() || pointerOn(pin_);
    default:
      return false;
    }
  }

private:
  QWidget &pin_;
};

/// Floats the pin's panel over every app, Space and full-screen app, without
/// ever activating OmaCap. Qt resets some of this when it recreates the
/// window, so it runs on every show, before the window orders front.
void configurePanel(QWidget &pin) {
  NSView *view = pinView(pin);
  NSWindow *window = view.window;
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
        NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary |
        NSWindowCollectionBehaviorCanJoinAllApplications;
    window.hidesOnDeactivate = NO;
    window.opaque = NO;
    window.backgroundColor = NSColor.clearColor;
    // The card paints its own shadow, inside its rounded frame.
    window.hasShadow = NO;
    window.colorSpace = NSColorSpace.sRGBColorSpace;
  } @catch (NSException *exception) {
    qWarning("omacap: could not float pin window: %s", exception.reason.UTF8String);
  }

  // Once per view, which Qt replaces when it recreates the native window. A
  // QWindow kept across that gets a second gate, which decides as the first.
  static const void *const hoverKey = &hoverKey;
  if (objc_getAssociatedObject(view, hoverKey))
    return;
  if (QWindow *qtWindow = pin.windowHandle())
    qtWindow->installEventFilter(new HoverGate(pin, *qtWindow));
  // The area holds its owner weakly; the view keeps the owner alive.
  OmaCapPinHover *hover = [[OmaCapPinHover alloc] initWithPin:&pin view:view];
  objc_setAssociatedObject(view, hoverKey, hover, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [view addTrackingArea:[[NSTrackingArea alloc]
                            initWithRect:NSZeroRect
                                 options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved |
                                         NSTrackingActiveAlways | NSTrackingInVisibleRect
                                   owner:hover
                                userInfo:nil]];
}

class UiHost;

/// A pin as workers see it: copied in and out under the registry's lock.
struct Entry {
  QString handle;
  QString title;
  QRect rect;
  bool visible = false;
};

/// What workers may read without the GUI thread.
struct Registry {
  std::mutex mutex;
  /// Where GUI work is posted. Null before the first pin and once the
  /// application is gone.
  UiHost *host = nullptr;
  /// Posted work would never run: the event loop has ended, or the
  /// application has begun to go and its event dispatcher with it.
  bool closed = false;
  int nextHandle = 0;
  QVector<Entry> pins;
  /// The primary screen first.
  QVector<Monitor> screens;

  Entry *find(const QString &handle) {
    const auto pin = std::ranges::find(pins, handle, &Entry::handle);
    return pin != pins.end() ? &*pin : nullptr;
  }
};

/// Never destroyed: pin.cpp's pool outlives main(), and its workers may
/// still ask after the application is gone.
Registry &registry() {
  static auto *const shared = new Registry;
  return *shared;
}

/// Lives on the GUI thread: owns the pins' widgets by handle, follows their
/// geometry and the screens into the registry, and runs posted work.
class UiHost final : public QObject {
public:
  UiHost() : QObject(QCoreApplication::instance()) {}

  [[nodiscard]] QWidget *pin(const QString &handle) const { return pins_.value(handle); }

  void track(QWidget &pin) {
    if (handles_.contains(&pin))
      return;
    Registry &shared = registry();
    QString handle;
    {
      const std::scoped_lock lock(shared.mutex);
      handle = QStringLiteral("pin-%1").arg(++shared.nextHandle);
      shared.pins.push_back({handle, pin.windowTitle(), pin.geometry(), pin.isVisible()});
    }
    handles_.insert(&pin, handle);
    pins_.insert(handle, &pin);
    pin.installEventFilter(this);
    // No context object: the registry forgets the pin even after the host.
    QObject::connect(&pin, &QObject::destroyed, [handle](QObject *gone) {
      Registry &shared = registry();
      UiHost *host = nullptr;
      {
        const std::scoped_lock lock(shared.mutex);
        shared.pins.removeIf([&](const Entry &entry) { return entry.handle == handle; });
        host = shared.host;
      }
      if (host) {
        host->handles_.remove(gone);
        host->pins_.remove(handle);
      }
    });
  }

  void refreshScreens() {
    QVector<Monitor> screens;
    const QScreen *primary = QGuiApplication::primaryScreen();
    for (const QScreen *screen : QGuiApplication::screens()) {
      const Monitor monitor{screen->geometry(), screen->availableGeometry(), false};
      if (screen == primary)
        screens.prepend(monitor);
      else
        screens.push_back(monitor);
    }
    Registry &shared = registry();
    const std::scoped_lock lock(shared.mutex);
    shared.screens = std::move(screens);
  }

protected:
  bool eventFilter(QObject *watched, QEvent *event) override {
    const QEvent::Type type = event->type();
    if (type != QEvent::Show && type != QEvent::Hide && type != QEvent::Move &&
        type != QEvent::Resize && type != QEvent::WindowTitleChange)
      return false;
    const auto handle = handles_.constFind(watched);
    if (handle == handles_.cend())
      return false;
    auto &pin = static_cast<QWidget &>(*watched);
    if (type == QEvent::Show)
      configurePanel(pin);
    Registry &shared = registry();
    const std::scoped_lock lock(shared.mutex);
    if (Entry *entry = shared.find(*handle)) {
      entry->title = pin.windowTitle();
      entry->rect = pin.geometry();
      entry->visible = type == QEvent::Show || (type != QEvent::Hide && pin.isVisible());
    }
    return false;
  }

private:
  QHash<const QObject *, QString> handles_;
  QHash<QString, QPointer<QWidget>> pins_;
};

/// Refuses posted work from now on. Under the lock, so a post in flight
/// finishes first.
void closeRegistry() {
  Registry &shared = registry();
  const std::scoped_lock lock(shared.mutex);
  shared.closed = true;
}

/// The GUI thread's host, made with the first pin. GUI thread only.
UiHost &ensureHost() {
  Registry &shared = registry();
  {
    const std::scoped_lock lock(shared.mutex);
    if (shared.host)
      return *shared.host;
  }
  auto *host = new UiHost;
  // One event loop per process: once exec() returns, nothing posted would
  // run. An application that never calls exec() has no aboutToQuit, and
  // its event dispatcher goes before the host does; ~QApplication runs post
  // routines first of all, so one closes the registry ahead of the
  // dispatcher whichever way the application ends.
  QObject::connect(qApp, &QCoreApplication::aboutToQuit, host, closeRegistry);
  qAddPostRoutine(closeRegistry);
  QObject::connect(host, &QObject::destroyed, [] {
    Registry &shared = registry();
    const std::scoped_lock lock(shared.mutex);
    shared.host = nullptr;
  });
  // Queued: a screen being removed may still be listed while it goes.
  const auto refresh = [host] {
    QMetaObject::invokeMethod(host, [host] { host->refreshScreens(); }, Qt::QueuedConnection);
  };
  const auto follow = [host, refresh](const QScreen *screen) {
    QObject::connect(screen, &QScreen::geometryChanged, host, refresh);
    QObject::connect(screen, &QScreen::availableGeometryChanged, host, refresh);
  };
  for (const QScreen *screen : QGuiApplication::screens())
    follow(screen);
  QObject::connect(qGuiApp, &QGuiApplication::screenAdded, host,
                   [follow, refresh](const QScreen *screen) {
                     follow(screen);
                     refresh();
                   });
  QObject::connect(qGuiApp, &QGuiApplication::screenRemoved, host, refresh);
  QObject::connect(qGuiApp, &QGuiApplication::primaryScreenChanged, host, refresh);
  host->refreshScreens();
  const std::scoped_lock lock(shared.mutex);
  shared.host = host;
  // A new host means a new application, whose loop has yet to run.
  shared.closed = false;
  return *host;
}

/// Queues `work` for the GUI thread, or refuses once nothing would run it.
/// The caller holds the registry's lock, which keeps the host and the event
/// dispatcher alive: closeRegistry() waits for it.
template <typename Work>
bool postLocked(Registry &shared, Work &&work) {
  if (!shared.host || shared.closed)
    return false;
  QMetaObject::invokeMethod(
      shared.host, [host = shared.host, work = std::forward<Work>(work)] { work(*host); },
      Qt::QueuedConnection);
  return true;
}

/// Posts `work` with the pin named `handle`, still open, on the GUI thread.
template <typename Work>
bool withPin(const QString &handle, Work &&work) {
  Registry &shared = registry();
  const std::scoped_lock lock(shared.mutex);
  const Entry *entry = shared.find(handle);
  return entry && entry->visible &&
         postLocked(shared, [handle, work = std::forward<Work>(work)](UiHost &host) {
           if (QWidget *pin = host.pin(handle); pin && pin->isVisible())
             work(*pin);
         });
}

/// Every display, from CoreGraphics, for before the first pin: no work
/// areas, the main display first.
QVector<Monitor> displayMonitors() {
  CGDirectDisplayID displays[32];
  uint32_t count = 0;
  if (CGGetActiveDisplayList(32, displays, &count) != kCGErrorSuccess)
    return {};
  QVector<Monitor> monitors;
  for (uint32_t index = 0; index < count; ++index) {
    const CGRect bounds = CGDisplayBounds(displays[index]);
    const QRect rect = QRectF(bounds.origin.x, bounds.origin.y, bounds.size.width,
                              bounds.size.height).toAlignedRect();
    if (displays[index] == CGMainDisplayID())
      monitors.prepend({rect, rect, false});
    else
      monitors.push_back({rect, rect, false});
  }
  return monitors;
}

} // namespace

void configureWindow(QWidget &pin) {
  pin.setWindowFlags(Qt::Tool | Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint |
                     Qt::NoDropShadowWindowHint);
  pin.setAttribute(Qt::WA_ShowWithoutActivating);
  pin.setAttribute(Qt::WA_TranslucentBackground);
  pin.setAttribute(Qt::WA_MacAlwaysShowToolWindow);
  ensureHost().track(pin);
}

QString uniqueTitle() {
  // One process holds every pin, so the process id alone names none of them.
  static std::atomic<int> next = 0;
  return QStringLiteral("omacap-pin %1-%2").arg(QCoreApplication::applicationPid()).arg(++next);
}

bool prepare() { return true; }

bool adopt(const Surface &pin) {
  // configureWindow() floated it before it showed; only confirm it is ours.
  Registry &shared = registry();
  const std::scoped_lock lock(shared.mutex);
  const Entry *entry = shared.find(pin.handle);
  return entry && entry->visible && shared.host && !shared.closed;
}

QVector<Surface> surfaces() {
  Registry &shared = registry();
  const std::scoped_lock lock(shared.mutex);
  QVector<Surface> pins;
  for (const Entry &entry : std::as_const(shared.pins)) {
    if (entry.visible)
      pins.push_back({entry.title, entry.handle, entry.rect, true, true});
  }
  return pins;
}

QVector<Monitor> monitors() {
  QVector<Monitor> result;
  {
    Registry &shared = registry();
    const std::scoped_lock lock(shared.mutex);
    result = shared.screens;
  }
  if (result.isEmpty())
    result = displayMonitors();
  if (result.isEmpty())
    return result;
  // The pointer's monitor is where the user is; otherwise the primary.
  const std::optional<QPoint> at = pointer();
  const auto focused = std::ranges::find_if(
      result, [&](const Monitor &monitor) { return at && monitor.geometry.contains(*at); });
  (focused != result.end() ? *focused : result.front()).focused = true;
  return result;
}

std::optional<QPoint> pointer() {
  // CoreGraphics' global space is Qt's: top-left origin, in points.
  const CGEventRef event = CGEventCreate(nullptr);
  if (!event)
    return std::nullopt;
  const CGPoint at = CGEventGetLocation(event);
  CFRelease(event);
  return QPoint(qFloor(at.x), qFloor(at.y));
}

bool move(const QString &handle, QPoint topLeft) {
  Registry &shared = registry();
  const std::scoped_lock lock(shared.mutex);
  Entry *entry = shared.find(handle);
  if (!entry || !entry->visible ||
      !postLocked(shared, [handle, topLeft](UiHost &host) {
        if (QWidget *pin = host.pin(handle))
          pin->move(topLeft);
      }))
    return false;
  // Report the target at once, as a compositor would; the move event that
  // follows confirms it.
  entry->rect.moveTopLeft(topLeft);
  return true;
}

bool raise(const QString &handle) {
  return withPin(handle, [](QWidget &pin) {
    // Not QWidget::raise(): on macOS it activates the app.
    if (NSWindow *window = pinView(pin).window)
      [window orderFrontRegardless];
    else
      pin.raise();
  });
}

bool focus(const QString &handle) {
  return withPin(handle, [](QWidget &pin) {
    NSView *view = pinView(pin);
    if (!view.window) {
      pin.activateWindow();
      return;
    }
    // A non-activating panel takes the keyboard without activating OmaCap,
    // so the app the user was in stays frontmost.
    [view.window makeFirstResponder:view];
    [view.window makeKeyAndOrderFront:nil];
  });
}

bool revealFile(const QString &path, QString &error) {
  const QFileInfo file(path);
  if (!file.isFile()) {
    error = QStringLiteral("Screenshot file is no longer available");
    return false;
  }
  Registry &shared = registry();
  const std::scoped_lock lock(shared.mutex);
  if (postLocked(shared, [path = file.absoluteFilePath()](UiHost &) {
        [NSWorkspace.sharedWorkspace
            activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:path.toNSString()] ]];
      }))
    return true;
  error = QStringLiteral("Could not open Finder");
  return false;
}

// AppKit hands a window drag to the window server, which may keep the
// release from the window and from local monitors alike; a short poll of the
// hardware state catches what the monitors miss. A drag can also end before
// the watch starts, so the first report is the state the watch starts in.
struct PrimaryButtonWatch::State {
  id globalMonitor = nil;
  id localMonitor = nil;
  QTimer poll;
  /// What was last reported since start().
  std::optional<bool> down;
  /// Advances on every stop(), so input read before it is dropped.
  quint64 generation = 0;
};

PrimaryButtonWatch::PrimaryButtonWatch(QObject *parent)
    : QObject(parent), state_(std::make_unique<State>()) {
  state_->poll.setInterval(kButtonPollMs);
}

PrimaryButtonWatch::~PrimaryButtonWatch() { stop(); }

void PrimaryButtonWatch::start() {
  stop();
  const quint64 generation = state_->generation;
  // Runs on this object's thread; reports changes only, and nothing once
  // stopped.
  const auto report = [this, generation](bool down) {
    if (state_->generation != generation || state_->down == down)
      return;
    state_->down = down;
    emit changed(down);
  };
  QObject::connect(&state_->poll, &QTimer::timeout, this, [report] {
    report(CGEventSourceButtonState(kCGEventSourceStateHIDSystemState, kCGMouseButtonLeft));
  });
  state_->poll.start();
  if (!usesCocoa())
    return;
  // Monitors run inside AppKit's event dispatch; queue the report so a
  // listener that stops the watch never removes a monitor from within it.
  const auto queue = [this, report](NSEvent *event) {
    const bool down = event.type == NSEventTypeLeftMouseDown;
    QMetaObject::invokeMethod(this, [report, down] { report(down); }, Qt::QueuedConnection);
  };
  const NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp;
  state_->globalMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask
                                                                 handler:^(NSEvent *event) {
                                                                   queue(event);
                                                                 }];
  state_->localMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask
                                                               handler:^NSEvent *(NSEvent *event) {
                                                                 queue(event);
                                                                 return event;
                                                               }];
}

void PrimaryButtonWatch::stop() {
  ++state_->generation;
  state_->poll.stop();
  QObject::disconnect(&state_->poll, &QTimer::timeout, this, nullptr);
  if (state_->globalMonitor)
    [NSEvent removeMonitor:state_->globalMonitor];
  if (state_->localMonitor)
    [NSEvent removeMonitor:state_->localMonitor];
  state_->globalMonitor = nil;
  state_->localMonitor = nil;
  state_->down.reset();
}

} // namespace pinhost

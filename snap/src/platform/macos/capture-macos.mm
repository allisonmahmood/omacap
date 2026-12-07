/** @fileoverview macOS behind capture.hpp's monitor, pointer and pixel
 *  probes, and prewarmScreenCapture() (screen-permission.hpp), which warms
 *  the ScreenCaptureKit content kept here.
 *
 *  A display is its CGDirectDisplayID. Geometry is CoreGraphics' global
 *  top-left points, the space Qt's screen geometry and the pointer share,
 *  negative origins included. Pixels come from SCScreenshotManager alone:
 *  the CGWindowList and CGDisplay image calls are gone at our macOS 15 floor.
 *  Probes and captures are safe on any thread: Qt's screens are read on the
 *  GUI thread alone (rememberScreenNames()). */
#include "capture.hpp"
#include "screen-permission.hpp"
#include "startup-timing.hpp"

#include <QGuiApplication>
#include <QHash>
#include <QScreen>
#include <QThread>
#include <QtEnvironmentVariables>
#include <QtGui/qscreen_platform.h>

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <memory>
#include <mutex>
#include <optional>
#include <vector>

namespace {
/// How long one ScreenCaptureKit request may take before a capture gives up.
constexpr std::int64_t kScreenCaptureKitTimeout = 5 * NSEC_PER_SEC;
/// Windows narrower or shorter than this, in points, are helpers, never
/// something to pick.
constexpr CGFloat kMinimumWindowExtent = 8;

const QString kPermissionError = QStringLiteral(
    "Screen capture failed: OmaCap needs the Screen Recording permission. Turn "
    "it on in System Settings > Privacy & Security > Screen Recording, then "
    "reopen OmaCap.");

// Displays

/// QScreen names by display. Remembered on the GUI thread, so a probe on a
/// worker names a display without touching Qt's screens there.
struct ScreenNames {
  std::mutex mutex;
  QHash<CGDirectDisplayID, QString> byDisplay;
};

ScreenNames &screenNames() {
  static ScreenNames names;
  return names;
}

/// Refreshes screenNames() from Qt. Does nothing off the GUI thread, so every
/// entry point calls it.
void rememberScreenNames() {
  if (!QThread::isMainThread())
    return;
  QHash<CGDirectDisplayID, QString> byDisplay;
  for (QScreen *screen : QGuiApplication::screens()) {
    // Absent under the offscreen platform: its screens are no display.
    const auto *cocoa = screen->nativeInterface<QNativeInterface::QCocoaScreen>();
    NSNumber *display = cocoa ? cocoa->nativeScreen().deviceDescription[@"NSScreenNumber"] : nil;
    if (display)
      byDisplay.insert(display.unsignedIntValue, screen->name());
  }
  ScreenNames &names = screenNames();
  const std::scoped_lock lock(names.mutex);
  names.byDisplay = std::move(byDisplay);
}

/// MonitorInfo::name: the display's QScreen name, which the editor finds its
/// screen by, or the display's ID where Qt names it nothing (virtual
/// displays).
QString displayName(CGDirectDisplayID display) {
  ScreenNames &names = screenNames();
  const std::scoped_lock lock(names.mutex);
  const QString name = names.byDisplay.value(display);
  return name.isEmpty() ? QString::number(display) : name;
}

QRect displayGeometry(CGDirectDisplayID display) {
  return QRectF::fromCGRect(CGDisplayBounds(display)).toRect();
}

/// The active displays, each mirror folded into the display it mirrors.
std::vector<CGDirectDisplayID> activeDisplays() {
  std::uint32_t count = 0;
  if (CGGetActiveDisplayList(0, nullptr, &count) != kCGErrorSuccess)
    return {};
  std::vector<CGDirectDisplayID> displays(count);
  if (CGGetActiveDisplayList(count, displays.data(), &count) != kCGErrorSuccess)
    return {};
  displays.resize(count);
  std::ranges::transform(displays, displays.begin(), &CGDisplayPrimaryDisplay);
  std::ranges::sort(displays);
  const auto duplicates = std::ranges::unique(displays);
  displays.erase(duplicates.begin(), duplicates.end());
  return displays;
}

std::optional<CGDirectDisplayID> displayAt(CGPoint point) {
  CGDirectDisplayID display = kCGNullDirectDisplay;
  std::uint32_t count = 0;
  if (CGGetDisplaysWithPoint(point, 1, &display, &count) != kCGErrorSuccess || count == 0)
    return std::nullopt;
  return CGDisplayPrimaryDisplay(display);
}

/// The display a MonitorInfo describes: by geometry, which our probes take
/// from the display itself, else by name.
std::optional<CGDirectDisplayID> displayFor(const MonitorInfo &monitor) {
  const std::vector<CGDirectDisplayID> displays = activeDisplays();
  if (const auto match = std::ranges::find(displays, monitor.geometry, &displayGeometry);
      match != displays.end())
    return *match;
  if (const auto match = std::ranges::find(displays, monitor.name, &displayName);
      match != displays.end())
    return *match;
  return std::nullopt;
}

bool describeDisplay(CGDirectDisplayID display, MonitorInfo &monitor, QString &error) {
  const QRect geometry = displayGeometry(display);
  if (geometry.isEmpty()) {
    error = QStringLiteral("Display %1 reported an empty geometry").arg(display);
    return false;
  }
  // The mode's pixel size is the backing store ScreenCaptureKit captures
  // (points times the backing scale, scaled Retina modes included), and
  // unlike NSScreen it can be asked for off the GUI thread.
  QSize pixels;
  if (CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display)) {
    pixels = QSize(static_cast<int>(CGDisplayModeGetPixelWidth(mode)),
                   static_cast<int>(CGDisplayModeGetPixelHeight(mode)));
    CGDisplayModeRelease(mode);
  }
  // Modes are unrotated; the bounds and the capture are not.
  if (qRound(CGDisplayRotation(display)) % 180 == 90)
    pixels.transpose();
  if (pixels.isEmpty())
    pixels = geometry.size();
  monitor = {.name = displayName(display),
             .geometry = geometry,
             .pixelSize = pixels,
             .scale = static_cast<qreal>(pixels.width()) / geometry.width()};
  return true;
}

std::optional<CGPoint> pointerLocation() {
  CGEventRef event = CGEventCreate(nullptr);
  if (!event)
    return std::nullopt;
  const CGPoint location = CGEventGetLocation(event);
  CFRelease(event);
  return location;
}

// Windows

/// Every on-screen window, frontmost first, the desktop's own left out.
NSArray<NSDictionary *> *onScreenWindows() {
  return CFBridgingRelease(CGWindowListCopyWindowInfo(
      kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
      kCGNullWindowID));
}

bool omacapOnScreen(NSArray<NSDictionary *> *windows) {
  const pid_t omacap = getpid();
  for (NSDictionary *window in windows) {
    if ([window[(__bridge id)kCGWindowOwnerPID] intValue] == omacap)
      return true;
  }
  return false;
}

/// The windows on `monitor` the picker offers, in the monitor's logical
/// coordinates and backmost first: the editor takes the last one under the
/// pointer as the one on top.
QVector<WindowTarget> windowTargets(NSArray<NSDictionary *> *windows,
                                    const MonitorInfo &monitor) {
  QVector<WindowTarget> targets;
  QHash<pid_t, QString> bundles;
  const pid_t omacap = getpid();
  const QRect bounds(QPoint(), monitor.geometry.size());
  for (NSDictionary *window in windows) {
    const pid_t owner = [window[(__bridge id)kCGWindowOwnerPID] intValue];
    // Apps' windows sit on layer 0; menus, the Dock and panels float above.
    if (owner == omacap || [window[(__bridge id)kCGWindowLayer] intValue] != 0 ||
        [window[(__bridge id)kCGWindowAlpha] doubleValue] <= 0)
      continue;
    CGRect frame;
    if (!CGRectMakeWithDictionaryRepresentation(
            (__bridge CFDictionaryRef)window[(__bridge id)kCGWindowBounds], &frame) ||
        frame.size.width < kMinimumWindowExtent || frame.size.height < kMinimumWindowExtent)
      continue;
    const QRect rect =
        QRectF::fromCGRect(frame).translated(-monitor.geometry.topLeft()).toAlignedRect() &
        bounds;
    if (rect.isEmpty())
      continue;

    auto bundle = bundles.constFind(owner);
    if (bundle == bundles.cend())
      bundle = bundles.insert(
          owner, QString::fromNSString(
                     [NSRunningApplication runningApplicationWithProcessIdentifier:owner]
                         .bundleIdentifier));
    const QString ownerName = QString::fromNSString(window[(__bridge id)kCGWindowOwnerName]);
    const QString appClass = bundle->isEmpty() ? ownerName : *bundle;
    QString title = QString::fromNSString(window[(__bridge id)kCGWindowName]);
    if (title.isEmpty())
      title = !ownerName.isEmpty() ? ownerName
              : !appClass.isEmpty() ? appClass
                                    : QStringLiteral("window");
    targets.push_back({rect, QString::number([window[(__bridge id)kCGWindowNumber] unsignedIntValue]),
                       std::move(title), appClass});
  }
  std::ranges::reverse(targets);
  return targets;
}

// ScreenCaptureKit

dispatch_time_t screenCaptureKitDeadline() {
  return dispatch_time(DISPATCH_TIME_NOW, kScreenCaptureKitTimeout);
}

QString describeFailure(NSError *error) {
  if ([error.domain isEqualToString:SCStreamErrorDomain] &&
      error.code == SCStreamErrorUserDeclined)
    return kPermissionError;
  return QStringLiteral("Screen capture failed: %1")
      .arg(error ? QString::fromNSString(error.localizedDescription)
                 : QStringLiteral("ScreenCaptureKit returned nothing"));
}

/// Asks ScreenCaptureKit for the displays and apps it can capture, waiting
/// up to kScreenCaptureKitTimeout. Nil, with `error` set, on failure.
SCShareableContent *fetchShareableContent(QString &error) {
  // Shared with the handler, which may still run after the wait gave up.
  struct Answer {
    SCShareableContent *content = nil;
    NSError *error = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
  };
  const auto answer = std::make_shared<Answer>();
  [SCShareableContent
      getShareableContentExcludingDesktopWindows:YES
                             onScreenWindowsOnly:YES
                               completionHandler:^(SCShareableContent *content,
                                                   NSError *failure) {
                                 answer->content = content;
                                 answer->error = failure;
                                 dispatch_semaphore_signal(answer->done);
                               }];
  if (dispatch_semaphore_wait(answer->done, screenCaptureKitDeadline()) != 0) {
    error = QStringLiteral("Screen capture failed: ScreenCaptureKit did not list the "
                           "displays within 5 s");
    return nil;
  }
  if (!answer->content)
    error = describeFailure(answer->error);
  return answer->content;
}

/// The last content fetched, kept while display changes are watched, which
/// prewarmScreenCapture() starts. A capture then skips the slow fetch.
struct ContentCache {
  /// Serializes fetches, and alone touches `content` and `fetchedIn`.
  dispatch_queue_t queue = dispatch_queue_create(
      "dev.omacap.screen-content",
      dispatch_queue_attr_make_with_autorelease_frequency(
          DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM));
  SCShareableContent *content = nil;
  std::uint64_t fetchedIn = 0;
  /// 0 while display changes go unwatched, then bumped by each one: content
  /// is current only in the generation it was fetched in.
  std::atomic<std::uint64_t> generation = 0;
};

ContentCache &contentCache() {
  static ContentCache cache;
  return cache;
}

/// On the cache's queue: whether the kept content is from this generation.
bool contentIsCurrent() {
  const ContentCache &cache = contentCache();
  return cache.content && cache.fetchedIn == cache.generation.load();
}

/// On the cache's queue: fresh content, kept when display changes are being
/// watched and none raced the fetch.
SCShareableContent *refreshContent(QString &error) {
  ContentCache &cache = contentCache();
  const std::uint64_t generation = cache.generation.load();
  SCShareableContent *content = fetchShareableContent(error);
  if (content && generation != 0 && cache.generation.load() == generation) {
    cache.content = content;
    cache.fetchedIn = generation;
  }
  return content;
}

SCDisplay *findDisplay(SCShareableContent *content, CGDirectDisplayID display) {
  for (SCDisplay *candidate in content.displays) {
    if (candidate.displayID == display)
      return candidate;
  }
  return nil;
}

SCRunningApplication *findOmacap(SCShareableContent *content) {
  const pid_t omacap = getpid();
  for (SCRunningApplication *application in content.applications) {
    if (application.processID == omacap)
      return application;
  }
  return nil;
}

/// Content that can capture `display`: the kept one when it is current,
/// else a fresh fetch. It lists only apps with windows on screen, so when
/// OmaCap shows one now (`showsOmacap`) content that does not know OmaCap
/// would let it into the capture.
SCShareableContent *shareableContent(CGDirectDisplayID display, bool showsOmacap,
                                     QString &error) {
  __block SCShareableContent *content = nil;
  QString *failure = &error; // Blocks copy C++ captures as const.
  dispatch_sync(contentCache().queue, ^{
    SCShareableContent *kept = contentCache().content;
    content = contentIsCurrent() && findDisplay(kept, display) &&
                      (!showsOmacap || findOmacap(kept))
                  ? kept
                  : refreshContent(*failure);
  });
  return content;
}

/// Fetches content in the background unless the kept content is current.
void warmContent() {
  dispatch_async(contentCache().queue, ^{
    if (contentIsCurrent() || !hasScreenCapturePermission())
      return;
    QString error;
    if (!refreshContent(error))
      qWarning().noquote() << "Could not warm screen capture:" << error;
  });
}

/// Each display reports a change twice, before and after: both outdate the
/// kept content, and after it the new layout is warmed.
void displaysChanged(CGDirectDisplayID, CGDisplayChangeSummaryFlags flags, void *) {
  contentCache().generation.fetch_add(1);
  if (!(flags & kCGDisplayBeginConfigurationFlag))
    warmContent();
}

/// SCScreenshotManager's answer. Shared with its handler, which may still
/// run after awaitScreenshot() gave up.
struct ScreenshotAnswer {
  /// A CGImage: ARC keeps it alive.
  id image = nil;
  NSError *error = nil;
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
};

/// Starts capturing `monitor` at its pixel size without OmaCap's own
/// windows. Null, with `error` set, when it cannot start.
std::shared_ptr<ScreenshotAnswer> startScreenshot(const MonitorInfo &monitor,
                                                  bool showsOmacap, QString &error) {
  if (!hasScreenCapturePermission()) {
    error = kPermissionError;
    return nullptr;
  }
  const std::optional<CGDirectDisplayID> display = displayFor(monitor);
  if (!display) {
    error = QStringLiteral("Screen capture failed: display %1 is no longer connected")
                .arg(monitor.name);
    return nullptr;
  }
  SCShareableContent *content = shareableContent(*display, showsOmacap, error);
  if (!content)
    return nullptr;
  SCDisplay *target = findDisplay(content, *display);
  if (!target) {
    error = QStringLiteral("Screen capture failed: ScreenCaptureKit cannot capture display %1")
                .arg(monitor.name);
    return nullptr;
  }
  SCRunningApplication *omacap = findOmacap(content);
  SCContentFilter *filter =
      [[SCContentFilter alloc] initWithDisplay:target
                         excludingApplications:omacap ? @[ omacap ] : @[]
                              exceptingWindows:@[]];

  const QSize pixels = monitor.pixelSize.isEmpty()
                           ? (QSizeF(monitor.geometry.size()) * monitor.scale).toSize()
                           : monitor.pixelSize;
  SCStreamConfiguration *configuration = [[SCStreamConfiguration alloc] init];
  configuration.width = static_cast<size_t>(pixels.width());
  configuration.height = static_cast<size_t>(pixels.height());
  configuration.scalesToFit = YES;
  configuration.captureResolution = SCCaptureResolutionBest;
  configuration.pixelFormat = kCVPixelFormatType_32BGRA;
  // What Qt paints in. A wide-gamut display's own space would read as sRGB
  // downstream and come out oversaturated.
  configuration.colorSpaceName = kCGColorSpaceSRGB;
  configuration.showsCursor = NO;

  auto answer = std::make_shared<ScreenshotAnswer>();
  [SCScreenshotManager captureImageWithFilter:filter
                                configuration:configuration
                            completionHandler:^(CGImageRef image, NSError *failure) {
                              answer->image = (__bridge id)image;
                              answer->error = failure;
                              dispatch_semaphore_signal(answer->done);
                            }];
  return answer;
}

/// `image` in Qt's ARGB32 premultiplied layout and in sRGB, whatever layout
/// and color space it came in.
QImage toQImage(CGImageRef image) {
  QImage converted(static_cast<int>(CGImageGetWidth(image)),
                   static_cast<int>(CGImageGetHeight(image)),
                   QImage::Format_ARGB32_Premultiplied);
  if (converted.isNull())
    return {};
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  // ARGB in host-order words: the BGRA bytes Qt's format keeps.
  CGContextRef context = CGBitmapContextCreate(
      converted.bits(), static_cast<size_t>(converted.width()),
      static_cast<size_t>(converted.height()), 8,
      static_cast<size_t>(converted.bytesPerLine()), srgb,
      static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedFirst) | kCGBitmapByteOrder32Host);
  CGColorSpaceRelease(srgb);
  if (!context)
    return {};
  CGContextSetBlendMode(context, kCGBlendModeCopy);
  // Bitmap rows run top-down, so the image lands upright.
  CGContextDrawImage(context, CGRectMake(0, 0, converted.width(), converted.height()), image);
  CGContextRelease(context);
  return converted;
}

QImage awaitScreenshot(const ScreenshotAnswer &answer, QString &error) {
  if (dispatch_semaphore_wait(answer.done, screenCaptureKitDeadline()) != 0) {
    error = QStringLiteral("Screen capture failed: ScreenCaptureKit did not capture the "
                           "display within 5 s");
    return {};
  }
  if (!answer.image) {
    error = describeFailure(answer.error);
    return {};
  }
  QImage image = toQImage((__bridge CGImageRef)answer.image);
  if (image.isNull())
    error = QStringLiteral("Screen capture failed: the captured image could not be read");
  return image;
}
} // namespace

bool probeFocusedMonitor(MonitorInfo &monitor, QString &error) {
  StartupTimingScope timing("display probe");
  rememberScreenNames();
  // Hyprland's focus follows the pointer between monitors; here the pointer
  // picks the display, and the main display stands in without one.
  const CGDirectDisplayID display =
      pointerLocation().and_then(displayAt).value_or(CGMainDisplayID());
  return describeDisplay(display, monitor, error);
}

bool probeMonitorAt(QPoint at, MonitorInfo &monitor, QString &error) {
  rememberScreenNames();
  const std::optional<CGDirectDisplayID> display = displayAt(CGPointMake(at.x(), at.y()));
  if (!display) {
    error = QStringLiteral("No display contains %1, %2").arg(at.x()).arg(at.y());
    return false;
  }
  return describeDisplay(*display, monitor, error);
}

std::optional<QPoint> probePointer() {
  return pointerLocation().transform([](CGPoint location) {
    return QPoint(static_cast<int>(std::floor(location.x)),
                  static_cast<int>(std::floor(location.y)));
  });
}

bool captureMonitorPixels(const MonitorInfo &monitor, CaptureData &capture,
                          bool includeWindows, QString &error) {
  StartupTimingScope timing("monitor pixels + window discovery");
  @autoreleasepool {
    rememberScreenNames();
    capture.monitor = monitor;
    capture.preserveSourceResolution = false;
    if (monitor.geometry.size().isEmpty()) {
      error = QStringLiteral("Focused monitor reported an empty geometry");
      return false;
    }

    NSArray<NSDictionary *> *windows = onScreenWindows();
    std::shared_ptr<ScreenshotAnswer> screenshot;
    const QString testCapture = qEnvironmentVariable("OMACAP_TEST_CAPTURE");
    if (!testCapture.isEmpty()) {
      if (!capture.source.load(testCapture)) {
        error = QStringLiteral("Screen capture failed: could not load test capture %1")
                    .arg(testCapture);
        return false;
      }
    } else if (screenshot = startScreenshot(monitor, omacapOnScreen(windows), error);
               !screenshot) {
      return false;
    }

    // While ScreenCaptureKit works.
    if (includeWindows) {
      capture.windows = windowTargets(windows, monitor);
      startupTimingMark("windows listed");
    }
    if (screenshot) {
      capture.source = awaitScreenshot(*screenshot, error);
      if (capture.source.isNull())
        return false;
    }
    startupTimingMark("output pixels available");
    capture.previewSize = monitor.geometry.size();
    return true;
  }
}

void prewarmScreenCapture() {
  if (!hasScreenCapturePermission())
    return;
  rememberScreenNames();
  // GUI thread only, so registering once needs no lock.
  if (ContentCache &cache = contentCache(); cache.generation.load() == 0) {
    CGDisplayRegisterReconfigurationCallback(&displaysChanged, nullptr);
    cache.generation.store(1);
  }
  warmContent();
}

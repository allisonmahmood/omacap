/** @fileoverview macOS behind backdrop-assets.hpp's currentWallpaperPath():
 *  the desktop picture of the screen under the pointer, as a file Qt can read
 *  at backdrop size. A picture Qt reads, that fits and is in sRGB already
 *  passes as it is; any other (HEIC, Display P3, 6K and larger) goes through
 *  ImageIO into an sRGB JPEG kept in the backdrop store until pruning finds
 *  it unused for a day. Dynamic desktops (`.madesktop`) and rotating folders
 *  have no single picture and give none, so the look falls back to its
 *  built-in backdrop.
 *
 *  AppKit answers which picture a screen shows only on the main thread. Call
 *  this there or from Qt's thread pool: a worker asks the main thread and
 *  waits for at most a second, and not at all once the application is
 *  closing down (which waits for the pool), so neither a busy main thread nor
 *  teardown can hang it. When the main thread does not answer in time, the
 *  worker takes its last reading, made on every call there and whenever
 *  spaces, screens or the desktop picture change. Files and ImageIO stay on
 *  the caller's thread. */
#include "backdrop-assets.hpp"

#include "capture.hpp"
#include "platform-traits.hpp"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QImageReader>
#include <QtEnvironmentVariables>

#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <map>
#include <mutex>
#include <utility>

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {
/// Longest edge a backdrop is ever shown at; loadBackdropAsset()'s too.
constexpr int kMaxEdge = 3840;

/// What the main thread last read from AppKit: each display's picture path,
/// empty for one that is no file.
struct Desktops {
  std::mutex mutex;
  std::condition_variable read;
  std::map<CGDirectDisplayID, QString> pictures;
  /// Counts reads, so a worker knows when the one it asked for is done.
  quint64 reads = 0;
};

/// Never destroyed: a worker may still hold it while statics go.
Desktops &desktops() {
  static auto *state = new Desktops;
  return *state;
}

void readDesktops();

/// Reads again whenever spaces, screens or the desktop picture change.
/// Main thread only, once.
void observeDesktops() {
  static bool observing = false;
  if (std::exchange(observing, true))
    return;
  void (^reread)(NSNotification *) = ^(NSNotification *) { readDesktops(); };
  NSOperationQueue *queue = NSOperationQueue.mainQueue;
  [NSWorkspace.sharedWorkspace.notificationCenter
      addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification
                  object:nil
                   queue:queue
              usingBlock:reread];
  [NSNotificationCenter.defaultCenter
      addObserverForName:NSApplicationDidChangeScreenParametersNotification
                  object:nil
                   queue:queue
              usingBlock:reread];
  [NSDistributedNotificationCenter.defaultCenter addObserverForName:@"com.apple.desktop.ready"
                                                             object:nil
                                                              queue:queue
                                                         usingBlock:reread];
}

/// Reads every screen's desktop picture from AppKit. Main thread only.
void readDesktops() {
  @autoreleasepool {
    std::map<CGDirectDisplayID, QString> pictures;
    for (NSScreen *screen in NSScreen.screens) {
      NSURL *url = [NSWorkspace.sharedWorkspace desktopImageURLForScreen:screen];
      pictures[[screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue]] =
          url.isFileURL ? QString::fromNSString(url.path) : QString();
    }
    Desktops &state = desktops();
    {
      const std::lock_guard lock(state.mutex);
      state.pictures = std::move(pictures);
      ++state.reads;
    }
    state.read.notify_all();
  }
  observeDesktops();
}

/// Has the main thread read the desktops now, waiting at most a second and
/// only while the application lives; see the file comment.
void askMainThread() {
  QCoreApplication *application = QCoreApplication::instance();
  if (!application || QCoreApplication::closingDown())
    return;
  Desktops &state = desktops();
  std::unique_lock lock(state.mutex);
  const quint64 asked = state.reads;
  QMetaObject::invokeMethod(application, &readDesktops, Qt::QueuedConnection);
  const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(1);
  // In short waits, so closing down is noticed within one.
  while (state.reads == asked && !QCoreApplication::closingDown() &&
         std::chrono::steady_clock::now() < deadline)
    state.read.wait_for(lock, std::chrono::milliseconds(20));
}

/// The display under the pointer, else the main one. CoreGraphics answers on
/// any thread.
CGDirectDisplayID displayUnderPointer() {
  CGEventRef event = CGEventCreate(nullptr);
  if (!event)
    return CGMainDisplayID();
  const CGPoint pointer = CGEventGetLocation(event);
  CFRelease(event);
  CGDirectDisplayID display = 0;
  uint32_t count = 0;
  return CGGetDisplaysWithPoint(pointer, 1, &display, &count) == kCGErrorSuccess && count > 0
             ? display
             : CGMainDisplayID();
}

/// The picture file behind the desktop now, or empty. $OMACAP_THEME_ROOT's
/// `background` stands in for it in tests, as it does on Linux.
QString desktopPicture() {
  const QString theme = qEnvironmentVariable("OMACAP_THEME_ROOT");
  if (!theme.isEmpty())
    return QFileInfo(QDir(theme).filePath(QStringLiteral("background"))).canonicalFilePath();
  if (NSThread.isMainThread)
    readDesktops();
  else
    askMainThread();
  const CGDirectDisplayID display = displayUnderPointer();
  Desktops &state = desktops();
  QString picture;
  {
    const std::lock_guard lock(state.mutex);
    auto found = state.pictures.find(display);
    if (found == state.pictures.end())
      found = state.pictures.find(CGMainDisplayID());
    if (found != state.pictures.end())
      picture = found->second;
  }
  return picture.isEmpty() ? QString() : QFileInfo(picture).canonicalFilePath();
}

/// Whether `source` needs no colour conversion: ImageIO finds no profile in
/// it, or finds sRGB's.
bool inSrgbAlready(const QString &source) {
  NSURL *url = [NSURL fileURLWithPath:source.toNSString()];
  CGImageSourceRef imageSource = CGImageSourceCreateWithURL((__bridge CFURLRef)url, nullptr);
  if (!imageSource)
    return true;
  NSDictionary *properties =
      CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nullptr));
  bool srgb = !properties[(__bridge NSString *)kCGImagePropertyProfileName];
  if (!srgb) {
    // Not decoded: only the space it would be decoded in is asked for.
    NSDictionary *options = @{(__bridge NSString *)kCGImageSourceShouldCache : @NO};
    CGImageRef picture =
        CGImageSourceCreateImageAtIndex(imageSource, 0, (__bridge CFDictionaryRef)options);
    CGColorSpaceRef space = picture ? CGImageGetColorSpace(picture) : nullptr;
    CFStringRef name = space ? CGColorSpaceGetName(space) : nullptr;
    srgb = name && CFEqual(name, kCGColorSpaceSRGB);
    if (picture)
      CGImageRelease(picture);
  }
  CFRelease(imageSource);
  return srgb;
}

/// Whether `source` can be shown as it is: Qt paints the pixels it reads as
/// sRGB, so it must read them, at backdrop size, and they must be sRGB.
bool showsAsItIs(const QString &source) {
  QImageReader reader(source);
  const QSize size = reader.canRead() ? reader.size() : QSize();
  return size.isValid() && std::max(size.width(), size.height()) <= kMaxEdge &&
         inSrgbAlready(source);
}

/// `picture` redrawn in sRGB, the space Qt paints in: Apple's own desktop
/// pictures are Display P3. Opaque, since it becomes a JPEG.
CGImageRef inSrgb(CGImageRef picture) {
  const auto width = CGImageGetWidth(picture);
  const auto height = CGImageGetHeight(picture);
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context = CGBitmapContextCreate(nullptr, width, height, 8, 0, srgb,
                                               kCGImageAlphaNoneSkipLast);
  CGColorSpaceRelease(srgb);
  if (!context)
    return nullptr;
  CGContextDrawImage(context, CGRectMake(0, 0, width, height), picture);
  CGImageRef redrawn = CGBitmapContextCreateImage(context);
  CGContextRelease(context);
  return redrawn;
}

/// `source` as a JPEG whose longest edge is at most kMaxEdge, upright and in
/// sRGB; nil when ImageIO cannot read it as a picture.
NSData *transcode(const QString &source) {
  NSURL *url = [NSURL fileURLWithPath:source.toNSString()];
  CGImageSourceRef imageSource = CGImageSourceCreateWithURL((__bridge CFURLRef)url, nullptr);
  if (!imageSource)
    return nil;
  NSDictionary *options = @{
    (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
    (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform : @YES,
    (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize : @(kMaxEdge),
  };
  CGImageRef thumbnail =
      CGImageSourceCreateThumbnailAtIndex(imageSource, 0, (__bridge CFDictionaryRef)options);
  CFRelease(imageSource);
  if (!thumbnail)
    return nil;
  CGImageRef picture = inSrgb(thumbnail);
  CGImageRelease(thumbnail);
  if (!picture)
    return nil;
  NSMutableData *jpeg = [NSMutableData data];
  CGImageDestinationRef destination = CGImageDestinationCreateWithData(
      (__bridge CFMutableDataRef)jpeg, CFSTR("public.jpeg"), 1, nullptr);
  bool written = false;
  if (destination) {
    NSDictionary *properties = @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality : @0.9};
    CGImageDestinationAddImage(destination, picture, (__bridge CFDictionaryRef)properties);
    written = CGImageDestinationFinalize(destination);
    CFRelease(destination);
  }
  CGImageRelease(picture);
  return written ? jpeg : nil;
}

/// Whether `cached` is a JPEG made earlier: a regular file of ours, never
/// reached through a link. Touched, so pruning sees it is still the
/// wallpaper.
bool reuseCached(const QByteArray &cached) {
  // O_NONBLOCK, so a FIFO in its place cannot hang the open.
  const int fd = ::open(cached.constData(), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0)
    return false;
  struct stat info{};
  const bool reused = ::fstat(fd, &info) == 0 && S_ISREG(info.st_mode) &&
                      info.st_uid == ::geteuid() && info.st_size > 0 &&
                      ::futimens(fd, nullptr) == 0;
  ::close(fd);
  return reused;
}

/// Writes `jpeg` to a new file in `root`, then renames it over `cached`,
/// which replaces whatever is there (a link too) without following it.
bool storeCached(const QString &root, const QByteArray &cached, NSData *jpeg) {
  QByteArray part = QFile::encodeName(QDir(root).filePath(QStringLiteral("macos-wallpaper-XXXXXX.part")));
  // Created 0600 with O_EXCL, which refuses a link in its place.
  const int fd = ::mkostemps(part.data(), 5, O_CLOEXEC);
  if (fd < 0)
    return false;
  const auto *bytes = static_cast<const char *>(jpeg.bytes);
  size_t left = jpeg.length;
  while (left > 0) {
    const ssize_t wrote = ::write(fd, bytes, left);
    if (wrote < 0 && errno == EINTR)
      continue;
    if (wrote <= 0)
      break;
    bytes += wrote;
    left -= size_t(wrote);
  }
  const bool written = left == 0 && ::fsync(fd) == 0;
  if (::close(fd) == 0 && written && ::rename(part.constData(), cached.constData()) == 0)
    return true;
  ::unlink(part.constData());
  return false;
}

/// `source`, or the JPEG standing in for it, or empty when it is no picture.
QString backdropReady(const QString &source) {
  const QByteArray encoded = QFile::encodeName(source);
  struct stat made{};
  if (::stat(encoded.constData(), &made) != 0 || !S_ISREG(made.st_mode))
    return {};
  if (showsAsItIs(source))
    return source;

  const QString state = platformStateRoot();
  const QString root = QDir(state).filePath(QStringLiteral("omacap/backdrops"));
  if (state.isEmpty() || !ensurePrivateDirectory(root))
    return {};
  // Named by the file it is made from, down to its inode and change time, so
  // an unchanged picture is never redone and one rewritten in place always
  // is, whatever its size and modification time say.
  QByteArray key = encoded;
  for (const qint64 part : {qint64(made.st_dev), qint64(made.st_ino), qint64(made.st_size),
                            qint64(made.st_mtimespec.tv_sec), qint64(made.st_mtimespec.tv_nsec),
                            qint64(made.st_ctimespec.tv_sec), qint64(made.st_ctimespec.tv_nsec)})
    key += '\n' + QByteArray::number(part);
  const QString cached = QDir(root).filePath(
      QStringLiteral("macos-wallpaper-%1.jpg")
          .arg(QString::fromLatin1(
              QCryptographicHash::hash(key, QCryptographicHash::Sha256).toHex().left(16))));
  const QByteArray cachedName = QFile::encodeName(cached);
  if (reuseCached(cachedName))
    return cached;
  NSData *jpeg = transcode(source);
  return jpeg && storeCached(root, cachedName, jpeg) ? cached : QString();
}
} // namespace

QString currentWallpaperPath() {
  @autoreleasepool {
    const QString source = desktopPicture();
    return source.isEmpty() ? QString() : backdropReady(source);
  }
}

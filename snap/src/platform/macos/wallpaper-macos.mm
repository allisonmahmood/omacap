/** @fileoverview macOS behind backdrop-assets.hpp's currentWallpaperPath():
 *  the desktop picture of the screen under the pointer, as a file Qt can read
 *  at backdrop size. A picture Qt reads and that fits passes as it is; any
 *  other (HEIC, 6K and larger) goes through ImageIO into a JPEG kept in the
 *  backdrop store until pruning finds it unused for a day. Dynamic desktops
 *  (`.madesktop`) and rotating folders have no single picture and give none,
 *  so the look falls back to its built-in backdrop. Safe on any thread. */
#include "backdrop-assets.hpp"

#include "capture.hpp"
#include "platform-traits.hpp"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QImageReader>
#include <QSaveFile>
#include <QtEnvironmentVariables>

#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>

#include <algorithm>

namespace {
/// Longest edge a backdrop is ever shown at; loadBackdropAsset()'s too.
constexpr int kMaxEdge = 3840;

NSScreen *screenUnderPointer() {
  CGEventRef event = CGEventCreate(nullptr);
  if (!event)
    return nil;
  const CGPoint pointer = CGEventGetLocation(event);
  CFRelease(event);
  CGDirectDisplayID display = 0;
  uint32_t count = 0;
  if (CGGetDisplaysWithPoint(pointer, 1, &display, &count) != kCGErrorSuccess || count == 0)
    return nil;
  for (NSScreen *screen in NSScreen.screens) {
    if ([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == display)
      return screen;
  }
  return nil;
}

/// The picture file behind the desktop now, or empty. $OMACAP_THEME_ROOT's
/// `background` stands in for it in tests, as it does on Linux.
QString desktopPicture() {
  const QString theme = qEnvironmentVariable("OMACAP_THEME_ROOT");
  if (!theme.isEmpty())
    return QFileInfo(QDir(theme).filePath(QStringLiteral("background"))).canonicalFilePath();
  NSScreen *pointed = screenUnderPointer();
  NSScreen *screen = pointed ? pointed : NSScreen.mainScreen;
  NSURL *url = screen ? [NSWorkspace.sharedWorkspace desktopImageURLForScreen:screen] : nil;
  return url.isFileURL ? QFileInfo(QString::fromNSString(url.path)).canonicalFilePath()
                       : QString();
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

/// `source`, or the JPEG standing in for it, or empty when it is no picture.
QString backdropReady(const QString &source) {
  const QFileInfo info(source);
  if (!info.isFile())
    return {};
  if (QImageReader reader(source); reader.canRead()) {
    const QSize size = reader.size();
    if (size.isValid() && std::max(size.width(), size.height()) <= kMaxEdge)
      return source;
  }

  const QString state = platformStateRoot();
  const QString root = QDir(state).filePath(QStringLiteral("omacap/backdrops"));
  if (state.isEmpty() || !ensurePrivateDirectory(root))
    return {};
  // Named by what it was made from, so an unchanged picture is never redone.
  const QByteArray made = source.toUtf8() + '\n' +
                          QByteArray::number(info.lastModified().toMSecsSinceEpoch()) + '\n' +
                          QByteArray::number(info.size());
  const QString cached = QDir(root).filePath(
      QStringLiteral("macos-wallpaper-%1.jpg")
          .arg(QString::fromLatin1(
              QCryptographicHash::hash(made, QCryptographicHash::Sha256).toHex().left(16))));
  if (QFile stored(cached); stored.exists()) {
    // Touched, so pruning sees it is still the wallpaper.
    if (stored.open(QIODevice::ReadWrite))
      static_cast<void>(stored.setFileTime(QDateTime::currentDateTime(),
                                           QFileDevice::FileModificationTime));
    return cached;
  }
  NSData *jpeg = transcode(source);
  if (!jpeg)
    return {};
  QSaveFile output(cached);
  if (!output.open(QIODevice::WriteOnly) ||
      output.write(static_cast<const char *>(jpeg.bytes), qint64(jpeg.length)) !=
          qint64(jpeg.length) ||
      !output.commit())
    return {};
  return cached;
}
} // namespace

QString currentWallpaperPath() {
  @autoreleasepool {
    const QString source = desktopPicture();
    return source.isEmpty() ? QString() : backdropReady(source);
  }
}

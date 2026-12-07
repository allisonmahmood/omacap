/** @fileoverview macOS behind capture.hpp's clipboard: the general
 *  NSPasteboard, written as real PNG bytes. NSPasteboard is safe off the main
 *  thread, and these run on workers that editor teardown can wait on, so
 *  nothing here may wait for the main thread. $OMACAP_PASTEBOARD names a
 *  private pasteboard to use instead, so checks never touch the user's
 *  clipboard. */
#include "capture.hpp"
#include "png.hpp"

#include <QBuffer>
#include <QFile>
#include <QtEnvironmentVariables>

#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>

namespace {
/// The pasteboard OmaCap copies to and pastes from.
NSPasteboard *pasteboard() {
  const QString name = qEnvironmentVariable("OMACAP_PASTEBOARD");
  return name.isEmpty() ? NSPasteboard.generalPasteboard
                        : [NSPasteboard pasteboardWithName:name.toNSString()];
}

/// Replaces what the pasteboard holds with `data` as `type`.
bool writeToPasteboard(NSData *data, NSPasteboardType type, QString &error) {
  NSPasteboard *board = pasteboard();
  [board clearContents];
  if (![board setData:data forType:type]) {
    error = QStringLiteral("Could not write to the clipboard");
    return false;
  }
  return true;
}

/// Decodes what Qt cannot (TIFF, HEIC and the rest ImageIO reads), in sRGB.
QImage decodeWithImageIO(NSData *data) {
  CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, nullptr);
  if (!source)
    return {};
  CGImageRef picture = CGImageSourceCreateImageAtIndex(source, 0, nullptr);
  CFRelease(source);
  if (!picture)
    return {};
  const auto width = CGImageGetWidth(picture);
  const auto height = CGImageGetHeight(picture);
  QImage image(int(width), int(height), QImage::Format_ARGB32_Premultiplied);
  image.fill(Qt::transparent);
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  // Format_ARGB32_Premultiplied is premultiplied ARGB in host byte order.
  CGContextRef context = CGBitmapContextCreate(
      image.bits(), width, height, 8, size_t(image.bytesPerLine()), srgb,
      kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
  CGColorSpaceRelease(srgb);
  if (context) {
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), picture);
    CGContextRelease(context);
  } else {
    image = {};
  }
  CGImageRelease(picture);
  return image;
}

/// Qt first, so a PNG keeps the logical size OmaCap wrote into it.
QImage decode(NSData *data) {
  if (data.length == 0)
    return {};
  const QImage image = QImage::fromData(QByteArray::fromNSData(data));
  return image.isNull() ? decodeWithImageIO(data) : image;
}
} // namespace

bool loadClipboardImage(QImage &image, QString &error) {
  image = {};
  error.clear();
  @autoreleasepool {
    NSPasteboard *board = pasteboard();
    // A file copied in Finder comes with its icon as an image: the file is
    // what the user means.
    NSArray<NSURL *> *files =
        [board readObjectsForClasses:@[ NSURL.class ]
                             options:@{
                               NSPasteboardURLReadingFileURLsOnlyKey : @YES,
                               NSPasteboardURLReadingContentsConformToTypesKey : @[ @"public.image" ],
                             }];
    for (NSURL *file in files) {
      image = decode([NSData dataWithContentsOfURL:file]);
      if (!image.isNull())
        return true;
    }
    image = decode([board dataForType:NSPasteboardTypePNG]);
    if (!image.isNull())
      return true;
    // Then any other picture, in the order the copying app ranked them.
    NSArray *readable = CFBridgingRelease(CGImageSourceCopyTypeIdentifiers());
    bool offered = files.count > 0;
    for (NSPasteboardType type in board.types) {
      if (![readable containsObject:type])
        continue;
      offered = true;
      image = decode([board dataForType:type]);
      if (!image.isNull())
        return true;
    }
    error = offered ? QStringLiteral("Clipboard image could not be decoded")
                    : QStringLiteral("Clipboard does not contain an image");
    return false;
  }
}

bool copyPngFileToClipboard(const QString &path, QString &error) {
  QFile input(path);
  if (!input.open(QIODevice::ReadOnly)) {
    error = QStringLiteral("Could not read screenshot snapshot: %1").arg(path);
    return false;
  }
  const QByteArray png = input.readAll();
  if (png.isEmpty()) {
    error = QStringLiteral("Screenshot snapshot is empty: %1").arg(path);
    return false;
  }
  @autoreleasepool {
    return writeToPasteboard(png.toNSData(), NSPasteboardTypePNG, error);
  }
}

bool copyImageToClipboard(const QImage &image, QString &error) {
  QByteArray png;
  QBuffer buffer(&png);
  if (!buffer.open(QIODevice::WriteOnly) || !writePng(image, buffer)) {
    error = QStringLiteral("Could not encode screenshot as PNG");
    return false;
  }
  @autoreleasepool {
    return writeToPasteboard(png.toNSData(), NSPasteboardTypePNG, error);
  }
}

bool copyTextToClipboard(const QString &text, QString &error) {
  if (text.isEmpty()) {
    error = QStringLiteral("No text found in selection");
    return false;
  }
  @autoreleasepool {
    NSPasteboard *board = pasteboard();
    [board clearContents];
    if (![board setString:text.toNSString() forType:NSPasteboardTypeString]) {
      error = QStringLiteral("Could not write to the clipboard");
      return false;
    }
    return true;
  }
}

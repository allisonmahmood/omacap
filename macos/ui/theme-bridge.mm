/** @fileoverview theme-bridge.hpp. macOS has no Omarchy theme to read, so
 *  the bridge writes one: a colors.toml in OmaCap's own theme directory,
 *  made from the system's appearance and accent colour. chrome-theme.cpp
 *  reads and watches it as it does an Omarchy theme, so a rewrite here
 *  repaints every open window. A theme directory that is not this user's
 *  own private one gets nothing written into it, and the chrome keeps its
 *  built-in colours. Off Cocoa (the offscreen platform, as in the checks)
 *  there is no system to follow and the dark palette is written once. */
#include "theme-bridge.hpp"

#include "capture.hpp"
#include "chrome-theme.hpp"
#include "platform-traits.hpp"

#include <QByteArray>
#include <QColor>
#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QObject>
#include <QString>
#include <QTimer>
#include <QtLogging>

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <functional>
#include <utility>

#include <fcntl.h>
#include <unistd.h>

#import <AppKit/AppKit.h>

namespace {

/// macOS's blue, which the system uses until the user picks another accent.
constexpr QRgb kDarkAccent = 0xff0a84ff;
constexpr QRgb kLightAccent = 0xff007aff;
/// The least an accent may stand out from the surface it is drawn on: it is
/// the selection's outline and the panels' border.
constexpr qreal kAccentContrast = 3.0;
/// The system posts its notifications a moment before the appearance they
/// announce can be read, and several for one change.
constexpr int kSettleMs = 150;

/// What the palette is made from.
struct Appearance {
  bool dark = true;
  QColor accent{kDarkAccent};
  bool operator==(const Appearance &) const = default;
};

qreal luminance(const QColor &color) {
  const auto linear = [](qreal value) {
    return value <= 0.04045 ? value / 12.92 : std::pow((value + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * linear(color.redF()) + 0.7152 * linear(color.greenF()) +
         0.0722 * linear(color.blueF());
}

qreal contrast(const QColor &a, const QColor &b) {
  const qreal first = luminance(a) + 0.05;
  const qreal second = luminance(b) + 0.05;
  return std::max(first, second) / std::min(first, second);
}

/// The theme file for `appearance`: every key chrome-theme.cpp reads, so
/// nothing is left to its fallbacks. Dark is charcoal with light ink, light
/// is near-white with dark ink; both take the accent for the selection, the
/// panels' border and the selected control.
QByteArray themeToml(const Appearance &appearance) {
  struct Tones {
    const char *background;
    const char *foreground;
    const char *muted;
    const char *warning;
    const char *inactiveBorder;
    const char *tooltip;
    const char *surfaceAlpha;
    const char *normalFill;
    const char *normalBorder;
    const char *hoverFill;
    const char *hoverBorder;
    const char *selectedFill;
    const char *tooltipBorder;
  };
  static constexpr Tones kDark{"#1b1b1f", "#f5f5f7", "#a1a1aa", "#ff9f0a", "#f5f5f74d",
                               "#2a2a2f", "0.94",    "0.05",    "0.12",    "0.11",
                               "0.22",    "0.18",    "0.14"};
  static constexpr Tones kLight{"#f7f7f9", "#1d1d1f", "#6e6e73", "#c93400", "#1d1d1f40",
                                "#ffffff", "0.96",    "0.04",    "0.14",    "0.09",
                                "0.24",    "0.14",    "0.16"};
  const Tones &tones = appearance.dark ? kDark : kLight;
  // Yellow on the light surface, or graphite on either, would otherwise be
  // lost.
  const QColor accent = readableOn(appearance.accent, QColor(QLatin1StringView(tones.background)),
                                   kAccentContrast);

  QByteArray toml;
  // A colour or a name is quoted; an opacity is a bare number.
  const auto line = [&toml](const char *key, const QByteArray &value, bool quoted = true) {
    const char *quote = quoted ? "'" : "";
    toml.append(key).append(" = ").append(quote).append(value).append(quote).append('\n');
  };
  toml += "# OmaCap writes this from the macOS appearance and accent colour, and\n"
          "# rewrites it when they change.\n";
  line("background", tones.background);
  line("foreground", tones.foreground);
  line("light_foreground", tones.muted);
  line("accent", accent.name(QColor::HexRgb).toLatin1());
  line("orange", tones.warning);
  line("hyprland_active_border", "accent");
  line("hyprland_inactive_border", tones.inactiveBorder);
  toml += "\n[hyprland]\n";
  line("active-border", "accent");
  toml += "\n[popups]\n";
  line("background", "background");
  line("background-alpha", tones.surfaceAlpha, false);
  line("text", "foreground");
  line("border", "accent");
  line("border-alpha", "1.0", false);
  toml += "\n[controls]\n";
  line("normal-color", "foreground");
  line("normal-fill-alpha", tones.normalFill, false);
  line("normal-border", "foreground");
  line("normal-border-alpha", tones.normalBorder, false);
  line("hover-cursor-color", "foreground");
  line("hover-cursor-fill-alpha", tones.hoverFill, false);
  line("hover-cursor-border", "foreground");
  line("hover-cursor-border-alpha", tones.hoverBorder, false);
  line("selected-color", "foreground");
  line("selected-fill-alpha", tones.selectedFill, false);
  line("selected-border", "accent");
  line("selected-border-alpha", "1.0", false);
  toml += "\n[tooltip]\n";
  line("background", tones.tooltip);
  line("background-alpha", "0.98", false);
  line("text", "foreground");
  line("border", "foreground");
  line("border-alpha", tones.tooltipBorder, false);
  return toml;
}

bool onCocoa() { return QGuiApplication::platformName() == QLatin1StringView("cocoa"); }

/// The system's appearance and accent colour as they are now; the dark
/// palette's own off Cocoa. GUI thread.
Appearance systemAppearance() {
  if (!onCocoa() || !NSApp)
    return {};
  NSAppearance *system = NSApp.effectiveAppearance;
  const bool dark = [[system bestMatchFromAppearancesWithNames:@[
    NSAppearanceNameAqua, NSAppearanceNameDarkAqua
  ]] isEqualToString:NSAppearanceNameDarkAqua];
  // The accent is a dynamic colour: it resolves against the appearance
  // current while it is read, and to sRGB, the space Qt paints in.
  __block NSColor *accent = nil;
  [system performAsCurrentDrawingAppearance:^{
    accent = [NSColor.controlAccentColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  }];
  if (!accent)
    return {dark, QColor(dark ? kDarkAccent : kLightAccent)};
  return {dark, QColor::fromRgbF(static_cast<float>(accent.redComponent),
                                 static_cast<float>(accent.greenComponent),
                                 static_cast<float>(accent.blueComponent))};
}

/// OmaCap's theme directory, made if it is not there; empty, with the reason
/// logged, when there is none to trust. Private from OmaCap's own directory
/// down, as the runtime directory is: ensurePrivateDirectory() refuses a
/// link, or another user's directory, only at the last name, and one at
/// `omacap` would put the theme wherever it points.
QString privateThemeDirectory() {
  const QString root = platformStateRoot();
  if (root.isEmpty()) {
    qWarning("No state directory for OmaCap's theme");
    return {};
  }
  const QString state = QDir(root).filePath(QStringLiteral("omacap"));
  const QString directory = QDir(state).filePath(QStringLiteral("theme"));
  if (ensurePrivateDirectory(state) && ensurePrivateDirectory(directory))
    return directory;
  qWarning("OmaCap's theme directory %s is not a private directory of this user's own",
           qUtf8Printable(directory));
  return {};
}

/// Replaces `directory`/colors.toml with `bytes` in one step, so the watcher
/// never reads half a file. Nothing is followed: the directory must be a
/// directory, the temporary file is made new, and the rename replaces a link
/// left at the name rather than writing through it.
bool writeThemeFile(const QString &directory, const QByteArray &bytes) {
  const int folder = ::open(QFile::encodeName(directory).constData(),
                            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (folder < 0)
    return false;
  // A name no other write has: two OmaCaps sharing a state directory would
  // otherwise unlink, or rename into place, each other's unfinished file.
  // Made new and 0600, or not at all.
  char temporary[] = ".colors.toml.XXXXXX";
  const int file = ::mkostempsat_np(folder, temporary, 0, O_CLOEXEC);
  bool written = file >= 0;
  for (qsizetype done = 0; written && done < bytes.size();) {
    const ssize_t count = ::write(file, bytes.constData() + done, size_t(bytes.size() - done));
    if (count < 0 && errno == EINTR)
      continue;
    written = count > 0;
    done += std::max<ssize_t>(count, 0);
  }
  if (file >= 0) {
    written = ::close(file) == 0 && written;
    written = written && ::renameat(folder, temporary, folder, "colors.toml") == 0;
    if (!written)
      ::unlinkat(folder, temporary, 0);
  }
  ::close(folder);
  return written;
}

} // namespace

/// Hears the system say its appearance or accent colour changed. GUI thread.
@interface OmaCapThemeObserver : NSObject
- (instancetype)initWithChange:(std::function<void()>)change;
/// Stops hearing, for good.
- (void)stop;
@end

@implementation OmaCapThemeObserver {
  std::function<void()> _change;
}

- (instancetype)initWithChange:(std::function<void()>)change {
  if ((self = [super init])) {
    _change = std::move(change);
    // Delivered at once: AppKit holds distributed notifications back while
    // the app is inactive, and a menu bar app is almost never active.
    for (NSString *name in @[
           @"AppleInterfaceThemeChangedNotification", @"AppleColorPreferencesChangedNotification"
         ])
      [NSDistributedNotificationCenter.defaultCenter
                 addObserver:self
                    selector:@selector(systemChanged:)
                        name:name
                      object:nil
          suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    // AppKit's own word that its colours, the accent among them, are new,
    // and that the app's appearance is.
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(systemChanged:)
                                               name:NSSystemColorsDidChangeNotification
                                             object:nil];
    [NSApp addObserver:self forKeyPath:@"effectiveAppearance" options:0 context:nullptr];
  }
  return self;
}

- (void)systemChanged:(NSNotification *)notification {
  static_cast<void>(notification);
  if (_change)
    _change();
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
  static_cast<void>(keyPath);
  static_cast<void>(object);
  static_cast<void>(change);
  static_cast<void>(context);
  if (_change)
    _change();
}

- (void)stop {
  if (!_change)
    return;
  _change = nullptr;
  [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  [NSApp removeObserver:self forKeyPath:@"effectiveAppearance"];
}

- (void)dealloc {
  [self stop];
}
@end

namespace {

/// Keeps the theme directory's colors.toml in step with the system. The
/// application owns it, so it stops with the application whichever way that
/// ends.
class ThemeBridge final : public QObject {
public:
  ThemeBridge() : QObject(qApp) {
    settle_.setSingleShot(true);
    settle_.setInterval(kSettleMs);
    QObject::connect(&settle_, &QTimer::timeout, this, [this] { write(); });
    write();
    if (!onCocoa() || !NSApp)
      return;
    observer_ = [[OmaCapThemeObserver alloc] initWithChange:[this] { settle_.start(); }];
    // Before the event loop is gone: nothing would run the timer after it.
    QObject::connect(qApp, &QCoreApplication::aboutToQuit, this, [this] { stop(); });
  }
  ~ThemeBridge() override { stop(); }

private:
  void stop() {
    settle_.stop();
    [observer_ stop];
    observer_ = nil;
  }

  /// Writes the palette for the system as it is now, unless that is what
  /// the file already holds.
  void write() {
    const Appearance appearance = systemAppearance();
    if (written_ && appearance == shown_)
      return;
    // Asked before every write, not only the first: the directory may have
    // been removed or replaced since, and nothing goes into one that is not
    // OmaCap's own.
    const QString directory = privateThemeDirectory();
    written_ = !directory.isEmpty() && writeThemeFile(directory, themeToml(appearance));
    shown_ = appearance;
    if (!written_)
      qWarning("Could not write OmaCap's theme");
  }

  QTimer settle_;
  Appearance shown_;
  bool written_ = false;
  OmaCapThemeObserver *observer_ = nil;
};

} // namespace

QColor readableOn(QColor color, const QColor &surface, qreal least) {
  color.setAlpha(255);
  QColor opaque = surface;
  opaque.setAlpha(255);
  const bool dark = contrast(Qt::white, opaque) >= contrast(Qt::black, opaque);
  const int target = dark ? 255 : 0;
  // What shows through a translucent surface is not known, so it is taken
  // over what leaves `color` least: white behind a dark one, black behind a
  // light one.
  const qreal alpha = surface.alphaF();
  const auto under = [alpha, target](int channel) {
    return qRound(channel * alpha + target * (1 - alpha));
  };
  const QColor flat(under(surface.red()), under(surface.green()), under(surface.blue()));
  const auto toward = [target](int channel) { return channel + qRound((target - channel) * 0.1); };
  for (int step = 0; step < 48 && contrast(color, flat) < least; ++step)
    color.setRgb(toward(color.red()), toward(color.green()), toward(color.blue()));
  return color;
}

void startMacThemeBridge() {
  const QString directory = privateThemeDirectory();
  if (directory.isEmpty()) {
    // Closed: no file written, no notification heard, no directory read or
    // watched. The chrome's built-in colours.
    initializeChromeTheme({});
    return;
  }
  // The file first, so the chrome's first read finds the palette.
  new ThemeBridge;
  initializeChromeTheme(directory);
}

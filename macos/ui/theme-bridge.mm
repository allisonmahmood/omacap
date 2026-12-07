/** @fileoverview theme-bridge.hpp. macOS has no Omarchy theme to read, so
 *  the bridge writes one: a colors.toml in OmaCap's own theme directory,
 *  made from the system's appearance and accent colour. chrome-theme.cpp
 *  reads and watches it as it does an Omarchy theme, so a rewrite here
 *  repaints every open window. Off Cocoa (the offscreen platform, as in the
 *  checks) there is no system to follow and the dark palette is written
 *  once. */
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

/// `accent`, moved away from `surface` until it stands out from it: yellow
/// on the light surface, or graphite on either, would otherwise be lost.
/// Towards white on the dark surface and black on the light one, a tenth of
/// the way at a time, so the hue holds as long as it can.
QColor readableAccent(QColor accent, const QColor &surface, bool dark) {
  accent.setAlpha(255);
  const int target = dark ? 255 : 0;
  const auto toward = [target](int channel) { return channel + qRound((target - channel) * 0.1); };
  for (int step = 0; step < 48 && contrast(accent, surface) < kAccentContrast; ++step)
    accent.setRgb(toward(accent.red()), toward(accent.green()), toward(accent.blue()));
  return accent;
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
  const QColor accent =
      readableAccent(appearance.accent, QColor(QLatin1StringView(tones.background)),
                     appearance.dark);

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

/// Replaces `directory`/colors.toml with `bytes` in one step, so the watcher
/// never reads half a file. Nothing is followed: the directory must be a
/// directory, the temporary file is made new, and the rename replaces a link
/// left at the name rather than writing through it.
bool writeThemeFile(const QString &directory, const QByteArray &bytes) {
  const int folder = ::open(QFile::encodeName(directory).constData(),
                            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (folder < 0)
    return false;
  static constexpr char kTemporary[] = ".colors.toml.new";
  // One left by an OmaCap that died mid-write.
  ::unlinkat(folder, kTemporary, 0);
  const int file = ::openat(folder, kTemporary,
                            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
  bool written = file >= 0;
  for (qsizetype done = 0; written && done < bytes.size();) {
    const ssize_t count = ::write(file, bytes.constData() + done, size_t(bytes.size() - done));
    if (count < 0 && errno == EINTR)
      continue;
    written = count > 0;
    done += std::max<ssize_t>(count, 0);
  }
  if (file >= 0)
    written = ::close(file) == 0 && written;
  written = written && ::renameat(folder, kTemporary, folder, "colors.toml") == 0;
  if (!written && file >= 0)
    ::unlinkat(folder, kTemporary, 0);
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

/// Keeps `directory`/colors.toml in step with the system. The application
/// owns it, so it stops with the application whichever way that ends.
class ThemeBridge final : public QObject {
public:
  explicit ThemeBridge(QString directory) : QObject(qApp), directory_(std::move(directory)) {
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
    written_ = writeThemeFile(directory_, themeToml(appearance));
    shown_ = appearance;
    if (!written_)
      qWarning("Could not write OmaCap's theme to %s", qUtf8Printable(directory_));
  }

  QString directory_;
  QTimer settle_;
  Appearance shown_;
  bool written_ = false;
  OmaCapThemeObserver *observer_ = nil;
};

} // namespace

void startMacThemeBridge() {
  const QString root = platformStateRoot();
  if (root.isEmpty()) {
    // Nowhere to keep a theme: the chrome's built-in colours.
    qWarning("No state directory for OmaCap's theme");
    initializeChromeTheme();
    return;
  }
  // Private from OmaCap's own directory down, as the runtime directory is:
  // a link at either name would put the theme wherever it points.
  const QString state = QDir(root).filePath(QStringLiteral("omacap"));
  const QString directory = QDir(state).filePath(QStringLiteral("theme"));
  if (!ensurePrivateDirectory(state) || !ensurePrivateDirectory(directory))
    qWarning("Could not make OmaCap's theme directory %s", qUtf8Printable(directory));
  // The file first, so the chrome's first read finds the palette.
  new ThemeBridge(directory);
  initializeChromeTheme(directory);
}

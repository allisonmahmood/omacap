#pragma once

#include <QBrush>
#include <QColor>
#include <QFileSystemWatcher>
#include <QFutureWatcher>
#include <QObject>
#include <QRectF>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVector>

// Theme snapshots are public value data shared between the worker and GUI.
// NOLINTBEGIN(misc-non-private-member-variables-in-classes)
struct ChromeThemeBorder {
  QVector<QColor> colors;
  qreal angle = 0.0;
  [[nodiscard]] QBrush brush(const QRectF &bounds) const;
  bool operator==(const ChromeThemeBorder &) const = default;
};

// Explicit, usable defaults also cover missing or malformed theme data. These
// are paint values only; Qt's platform theme and the chrome fonts stay pinned.
struct ChromeTheme {
  // Viewfinder. Only the controls use this palette, never the artwork.
  static constexpr QRgb ink = 0xff15130f;
  static constexpr QRgb paper = 0xfffffdf5;
  static constexpr QRgb green = 0xff91dd5a;
  static constexpr QRgb blue = 0xff1263e6;
  bool dark = false;
  QColor surface{dark ? 0xff292722 : paper};
  QColor foreground{dark ? paper : ink};
  QColor canvasSurface{dark ? 0xff1e1d19 : 0xffe6e3d6};
  QColor scrim{0, 0, 0};
  QColor onScrim{paper};
  QColor muted{dark ? 0xffc7c3b6 : 0xff605d53};
  QColor accent{dark ? 0xff93bfff : blue};
  QColor accentText{dark ? ink : paper};
  QColor primary{green};
  QColor primaryText{ink};
  QColor warning{dark ? 0xffffbf35 : 0xffa33712};
  QColor button = surface;
  QColor buttonHover{dark ? 0xff434039 : 0xffebe8db};
  QColor buttonSelected{dark ? 0xff304566 : 0xffdce9ff};
  QColor buttonText = foreground;
  QColor buttonHoverText = foreground;
  QColor buttonSelectedText = foreground;
  QColor tool{blue};
  QColor toolText{paper};
  ChromeThemeBorder buttonBorder{{Qt::transparent}};
  ChromeThemeBorder buttonHoverBorder{{Qt::transparent}};
  ChromeThemeBorder buttonSelectedBorder{{QColor(ink)}};
  ChromeThemeBorder activeBorder{{accent}};
  ChromeThemeBorder inactiveBorder{{QColor(ink)}};
  ChromeThemeBorder selectionBorder{{accent}};
  ChromeThemeBorder panelBorder{{dark ? QColor(0xffaba697) : QColor(ink)}};
  QColor shadow{ink};
  int shadowOffset = 3;
  int outline = 2;
  QColor tooltipBackground = surface;
  QColor tooltipText = foreground;
  QColor tooltipBorder = panelBorder.colors.first();
  QColor toastBackground = surface;
  QColor toastText = foreground;
  [[nodiscard]] QString tooltipStyleSheet() const;
  [[nodiscard]] QString fileDialogStyleSheet() const;
  bool operator==(const ChromeTheme &) const = default;
};
// NOLINTEND(misc-non-private-member-variables-in-classes)

/// Omarchy's current directory, as Turin's video side finds it:
/// `$OMACAP_THEME_ROOT` (tests point it at a fixture), else
/// `$XDG_STATE_HOME/omarchy/current`, else `~/.config/omarchy/current`.
[[nodiscard]] QString omarchyCurrentDirectory();
/// A launch-time choice. Only System and Custom watch files after startup.
enum class ChromeMode { System, Light, Dark, Custom };
[[nodiscard]] ChromeMode chromeMode();
[[nodiscard]] QString omarchyThemeDirectory();
// Disk reads and parsing belong on a worker, never in a paint/input handler.
[[nodiscard]] ChromeTheme loadChromeTheme(const QString &directory);
/// Shared paint values. No file access or initialization in the paint path.
[[nodiscard]] const ChromeTheme &chromeTheme();
[[nodiscard]] QColor chromeAlpha(QColor color, int alpha);
/// Called once by main; workers load the palette and watch live theme changes.
/// Only System uses systemDirectory. On Mac the bridge validates it first
/// and supplies the appearance for the first frame while the palette loads.
void initializeChromeTheme(ChromeMode mode, const QString &systemDirectory = {},
                           bool systemDark = false);
/// Ends initializeChromeTheme(): the directory is no longer read or watched,
/// and the chrome, open windows included, is back on its built-in colours.
/// For a theme directory that can no longer be trusted (macOS's theme
/// bridge). GUI thread.
void resetChromeTheme();

class ChromeThemeWatcher final : public QObject {
  Q_OBJECT
public:
  ChromeThemeWatcher(ChromeMode mode, const QString &systemDirectory,
                     QObject *parent = nullptr, bool systemDark = false);
  [[nodiscard]] const ChromeTheme &theme() const { return theme_; }

signals:
  void changed();

private:
  struct Snapshot {
    ChromeTheme theme;
    QStringList paths;
  };
  void reload();
  QString directory_;
  ChromeTheme theme_;
  QFileSystemWatcher files_;
  QTimer debounce_;
  QFutureWatcher<Snapshot> loader_;
  bool loading_ = false;
  bool pending_ = false;
  bool rearm_ = false;
};

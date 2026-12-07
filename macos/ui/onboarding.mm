/** @fileoverview onboarding.hpp: one small window that says why OmaCap needs
 *  to record the screen and how to allow it, then gets out of the way the
 *  moment it is allowed. It floats, so its steps stay readable beside System
 *  Settings, and it is drawn in the chrome's colours under a title bar that
 *  takes them too. While it is up, and only then, it asks once a second
 *  whether the permission came. It has no parent, so it is deleted as the
 *  application begins to go. Off Cocoa (the offscreen platform, as in the
 *  checks) there is no one to ask and no window. */
#include "onboarding.hpp"

#include "capture.hpp"
#include "chrome-theme.hpp"
#include "overlay-chrome.hpp"
#include "screen-permission.hpp"
#include "theme-bridge.hpp"

#include <QAbstractButton>
#include <QAbstractTextDocumentLayout>
#include <QCoreApplication>
#include <QCursor>
#include <QFontMetrics>
#include <QGuiApplication>
#include <QKeyEvent>
#include <QList>
#include <QPainter>
#include <QPainterPath>
#include <QPalette>
#include <QPen>
#include <QPointer>
#include <QProcess>
#include <QScreen>
#include <QTextDocument>
#include <QTimer>
#include <QWidget>
#include <QtLogging>

#include <array>
#include <utility>

#import <AppKit/AppKit.h>

using namespace Qt::StringLiterals;

namespace {

/// How often the window asks whether the permission came, while it is up.
constexpr int kPollMs = 1000;
constexpr int kWidth = 460;
constexpr int kSide = 32;
constexpr int kButtonHeight = 34;

bool onCocoa() { return QGuiApplication::platformName() == QLatin1StringView("cocoa"); }

/// The bundled display face, for the one headline.
QFont headlineFont(int pixelSize) {
  QFont font(annotationTextFontName(TextFont::InterDisplay));
  font.setWeight(QFont::DemiBold);
  font.setPixelSize(pixelSize);
  return font;
}

/// A button in the chrome's colours: the accent for the one that moves
/// things on, the toolbar's quiet fill for the other.
class PillButton final : public QAbstractButton {
public:
  PillButton(const QString &text, bool primary, QWidget *parent)
      : QAbstractButton(parent), primary_(primary) {
    setText(text);
    // The window keeps the keys: Return and Esc are its own.
    setFocusPolicy(Qt::NoFocus);
    setAttribute(Qt::WA_Hover);
    setFixedSize(QFontMetrics(chromeFont(13, primary_)).horizontalAdvance(text) + 34,
                 kButtonHeight);
  }

protected:
  void paintEvent(QPaintEvent *) override {
    const ChromeTheme &theme = chromeTheme();
    QPainter painter(this);
    painter.setRenderHint(QPainter::Antialiasing);
    const QRectF pill = QRectF(rect()).adjusted(0.5, 0.5, -0.5, -0.5);
    const bool hovered = underMouse();
    if (primary_) {
      painter.setPen(Qt::NoPen);
      painter.setBrush(isDown() ? theme.accent.darker(118)
                       : hovered ? theme.accent.lighter(108)
                                 : theme.accent);
    } else {
      painter.setPen(QPen((hovered ? theme.buttonHoverBorder : theme.buttonBorder).brush(pill), 1));
      painter.setBrush(isDown() ? theme.buttonSelected
                       : hovered ? theme.buttonHover
                                 : theme.button);
    }
    painter.drawRoundedRect(pill, 9, 9);
    painter.setFont(chromeFont(13, primary_));
    painter.setPen(primary_ ? theme.accentText : theme.buttonText);
    painter.drawText(rect(), Qt::AlignCenter, text());
  }

private:
  bool primary_;
};

/// What a shell runs to reopen the bundle named by its $0 once process `pid`
/// is gone: `open` on a running app would only bring it forward. It opens
/// the bundle as Finder would, so the new OmaCap is LaunchServices' and the
/// permission is its own, and gives up waiting after ten seconds.
QString relaunchScript(qint64 pid) {
  return u"n=0; while /bin/kill -0 %1 2>/dev/null && [ $n -lt 100 ]; do /bin/sleep 0.1; "
         u"n=$((n+1)); done; exec /usr/bin/open \"$0\""_s.arg(pid);
}

/// Starts OmaCap again, as macOS wants after some grants, and quits this
/// one.
void relaunchApp() {
  NSURL *bundle = NSBundle.mainBundle.bundleURL;
  if (![bundle.pathExtension isEqualToString:@"app"]) {
    qWarning("OmaCap is not running from its app bundle: quit and open it again by hand");
    return;
  }
  // The shell outlives this process, and takes the bundle as an argument,
  // never as part of what it runs.
  if (!QProcess::startDetached(u"/bin/sh"_s,
                               {u"-c"_s, relaunchScript(QCoreApplication::applicationPid()),
                                QString::fromNSString(bundle.path)})) {
    qWarning("Could not start the helper that reopens OmaCap");
    return;
  }
  QCoreApplication::quit();
}

/// The first-run window. One at a time; closing it deletes it. GUI thread.
class OnboardingWindow final : public QWidget {
public:
  OnboardingWindow() {
    setWindowFlags(Qt::Window | Qt::CustomizeWindowHint | Qt::WindowTitleHint |
                   Qt::WindowCloseButtonHint | Qt::WindowStaysOnTopHint);
    setAttribute(Qt::WA_DeleteOnClose);
    setAttribute(Qt::WA_QuitOnClose, false);
    setWindowTitle(u"OmaCap"_s);

    settings_ = new PillButton(u"Open System Settings"_s, true, this);
    relaunch_ = new PillButton(u"Relaunch OmaCap"_s, false, this);
    done_ = new PillButton(u"Done"_s, true, this);
    QObject::connect(settings_, &QAbstractButton::clicked, this, [] {
      // The request puts OmaCap in the list, and prompts the first time;
      // only the switch in System Settings grants.
      requestScreenCapturePermission();
      openScreenCaptureSettings();
    });
    QObject::connect(relaunch_, &QAbstractButton::clicked, this, relaunchApp);
    QObject::connect(done_, &QAbstractButton::clicked, this, [this] { close(); });

    poll_.setInterval(kPollMs);
    QObject::connect(&poll_, &QTimer::timeout, this, [this] {
      if (hasScreenCapturePermission())
        finish();
    });
    layOut();
  }

  /// Brings the window forward for `onGranted`, which replaces any earlier
  /// caller's. Already granted, it says so and tells the caller at once.
  void present(std::function<void()> onGranted) {
    onGranted_ = std::move(onGranted);
    if (const bool granted = hasScreenCapturePermission(); granted != granted_) {
      granted_ = granted;
      layOut();
    }
    if (!isVisible()) {
      QScreen *screen = QGuiApplication::screenAt(QCursor::pos());
      if (!screen)
        screen = QGuiApplication::primaryScreen();
      if (screen) {
        const QRect available = screen->availableGeometry();
        move(available.center().x() - width() / 2,
             available.top() + (available.height() - height()) * 2 / 5);
      }
      show();
    }
    // An accessory app's window opens behind the app in front otherwise.
    if (onCocoa())
      [NSApp activate];
    raise();
    activateWindow();
    if (granted_)
      tell();
  }

protected:
  void showEvent(QShowEvent *event) override {
    blendTitleBar();
    if (!granted_)
      poll_.start();
    QWidget::showEvent(event);
  }

  void hideEvent(QHideEvent *event) override {
    poll_.stop();
    QWidget::hideEvent(event);
  }

  void keyPressEvent(QKeyEvent *event) override {
    const bool closes = event->key() == Qt::Key_Escape ||
                        (event->key() == Qt::Key_W && event->modifiers() == Qt::ControlModifier);
    if (closes)
      close();
    else if (event->key() == Qt::Key_Return || event->key() == Qt::Key_Enter)
      (granted_ ? done_ : settings_)->click();
    else
      QWidget::keyPressEvent(event);
  }

  void paintEvent(QPaintEvent *) override {
    const ChromeTheme &theme = chromeTheme();
    // The theme may have changed since the title bar took its colour.
    blendTitleBar();
    QPainter painter(this);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.fillRect(rect(), theme.canvasSurface);

    // OmaCap's mark: a viewfinder's corners around a point.
    painter.setPen(Qt::NoPen);
    painter.setBrush(chromeAlpha(theme.accent, 38));
    painter.drawRoundedRect(mark_, 12, 12);
    const QRectF frame = mark_.adjusted(11, 11, -11, -11);
    QPainterPath corners;
    for (const qreal towardX : {1.0, -1.0}) {
      for (const qreal towardY : {1.0, -1.0}) {
        const QPointF corner(towardX > 0 ? frame.left() : frame.right(),
                             towardY > 0 ? frame.top() : frame.bottom());
        corners.moveTo(corner.x() + towardX * 7, corner.y());
        corners.lineTo(corner.x() + towardX * 4, corner.y());
        corners.quadTo(corner, QPointF(corner.x(), corner.y() + towardY * 4));
        corners.lineTo(corner.x(), corner.y() + towardY * 7);
      }
    }
    painter.setPen(QPen(theme.accent, 2.25, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
    painter.setBrush(Qt::NoBrush);
    painter.drawPath(corners);
    painter.setPen(Qt::NoPen);
    painter.setBrush(theme.accent);
    painter.drawEllipse(mark_.center(), 2.6, 2.6);

    if (!steps_.isEmpty()) {
      const QRectF panel = steps_.adjusted(0.5, 0.5, -0.5, -0.5);
      painter.setPen(QPen(theme.buttonBorder.brush(panel), 1));
      painter.setBrush(theme.button);
      painter.drawRoundedRect(panel, 12, 12);
      painter.setFont(chromeFont(12, true));
      for (qsizetype index = 0; index < numbers_.size(); ++index) {
        painter.setPen(Qt::NoPen);
        painter.setBrush(chromeAlpha(theme.accent, 46));
        painter.drawEllipse(numbers_[index]);
        // Text, so 4.5 to 1 against the panel: an accent that passes as a
        // mark may not.
        painter.setPen(readableOn(theme.accent, theme.surface, 4.5));
        painter.drawText(numbers_[index], Qt::AlignCenter, QString::number(index + 1));
      }
    }

    for (const Block &block : std::as_const(blocks_)) {
      QTextDocument text;
      fill(text, block);
      QAbstractTextDocumentLayout::PaintContext context;
      context.palette.setColor(QPalette::Text, block.quiet ? theme.muted : theme.foreground);
      painter.save();
      painter.translate(block.at);
      text.documentLayout()->draw(&painter, context);
      painter.restore();
    }
  }

private:
  /// A run of text, wrapped to `width`: HTML, for the names in bold.
  struct Block {
    QString html;
    QFont font;
    qreal width;
    /// In the muted colour, for what explains rather than instructs.
    bool quiet;
    QPointF at;
  };

  static void fill(QTextDocument &text, const Block &block) {
    text.setDocumentMargin(0);
    text.setDefaultFont(block.font);
    text.setHtml(block.html);
    text.setTextWidth(block.width);
  }

  /// Adds `html` at `x`, `y`, wrapped to `width`, and returns where it ends.
  qreal place(const QString &html, const QFont &font, qreal width, bool quiet, qreal x, qreal y) {
    const Block block{html, font, width, quiet, QPointF(x, y)};
    QTextDocument text;
    fill(text, block);
    blocks_ << block;
    return y + text.size().height();
  }

  /// Lays the window out for what it has to say: how to grant the
  /// permission, or that it is granted.
  void layOut() {
    blocks_.clear();
    numbers_.clear();
    steps_ = {};
    const qreal inner = kWidth - 2 * kSide;
    qreal y = 14;
    mark_ = QRectF(kSide, y, 44, 44);
    y = mark_.bottom() + 18;
    y = place(granted_ ? u"Screen recording is on"_s : u"Allow screen recording"_s,
              headlineFont(24), inner, false, kSide, y) +
        8;
    y = place(granted_ ? u"OmaCap can capture your screen. Take a screenshot from the menu bar "
                         u"or with your shortcut."_s
                       : u"OmaCap freezes your screen the instant you capture and finds the "
                         u"windows on it, so picking a region or a window never waits. macOS "
                         u"asks your permission for that first."_s,
              chromeFont(13), inner, true, kSide, y) +
        22;
    if (!granted_) {
      static const std::array kSteps{
          u"Click <b>Open System Settings</b>."_s,
          u"Turn on <b>OmaCap</b> under Privacy &amp; Security → <b>Screen &amp; System Audio "
          u"Recording</b>."_s,
          u"Come back here. If macOS asks you to quit and reopen, click <b>Relaunch OmaCap</b>."_s,
      };
      constexpr qreal padding = 16;
      constexpr qreal number = 22;
      constexpr qreal gap = 12;
      const qreal top = y;
      y += padding;
      for (const QString &step : kSteps) {
        numbers_ << QRectF(kSide + padding, y, number, number);
        // The first line sits level with its number.
        y = std::max(place(step, chromeFont(13), inner - 2 * padding - number - gap, false,
                           kSide + padding + number + gap, y + 2),
                     y + number) +
            gap;
      }
      y += padding - gap;
      steps_ = QRectF(kSide, top, inner, y - top);
      y += 24;
    }
    settings_->setVisible(!granted_);
    relaunch_->setVisible(!granted_);
    done_->setVisible(granted_);
    const int row = qRound(y);
    done_->move(kWidth - kSide - done_->width(), row);
    settings_->move(kWidth - kSide - settings_->width(), row);
    relaunch_->move(settings_->x() - 10 - relaunch_->width(), row);
    setFixedSize(kWidth, row + kButtonHeight + 28);
    update();
  }

  /// Gives the title bar the window's own colour, so the card runs to the
  /// top with only the close button on it.
  void blendTitleBar() {
    if (!onCocoa() || !internalWinId())
      return;
    const QColor surface = chromeTheme().canvasSurface;
    if (surface == titleBar_)
      return;
    NSWindow *window = ((__bridge NSView *)reinterpret_cast<void *>(internalWinId())).window;
    if (!window)
      return;
    window.titlebarAppearsTransparent = YES;
    window.titleVisibility = NSWindowTitleHidden;
    window.backgroundColor = [NSColor colorWithSRGBRed:surface.redF()
                                                 green:surface.greenF()
                                                  blue:surface.blueF()
                                                 alpha:1];
    titleBar_ = surface;
  }

  /// The permission came while the window waited for it.
  void finish() {
    granted_ = true;
    close();
    tell();
  }

  /// Tells the caller, once.
  void tell() {
    if (const auto granted = std::exchange(onGranted_, {}))
      granted();
  }

  PillButton *settings_ = nullptr;
  PillButton *relaunch_ = nullptr;
  PillButton *done_ = nullptr;
  QTimer poll_;
  std::function<void()> onGranted_;
  /// Which of its two things the window says.
  bool granted_ = false;
  QRectF mark_;
  QRectF steps_;
  QList<QRectF> numbers_;
  QList<Block> blocks_;
  /// The colour the title bar has, to change it only with the theme.
  QColor titleBar_;
};

QPointer<OnboardingWindow> window;

/// Deletes the window, if it is up. GUI thread; safe to run again.
void deleteWindow() { delete window.data(); }

/// Runs as each application is made, on its thread, once the platform is
/// known. ~QApplication destroys a parentless widget's window but leaves the
/// widget, so the window goes first: with the event loop, and in a post
/// routine (~QApplication runs those first of all) for an application that
/// ends without having run one, or shows the window after its loop is gone.
void deleteWindowWithApplication() {
  if (!onCocoa())
    return;
  QObject::connect(qApp, &QCoreApplication::aboutToQuit, qApp, deleteWindow);
  qAddPostRoutine(deleteWindow);
}
Q_COREAPP_STARTUP_FUNCTION(deleteWindowWithApplication)

} // namespace

void showOnboardingWindow(std::function<void()> onGranted) {
  if (!onCocoa())
    return;
  if (!window)
    window = new OnboardingWindow;
  window->present(std::move(onGranted));
}

bool isOnboardingVisible() { return window && window->isVisible(); }

/** @fileoverview app-host.hpp: one request per process for now, as on
 *  Linux. The capture path waits on ScreenCaptureKit (T5) and the overlay
 *  (T7); until then it fails before showing anything. */
#include "app-host.hpp"

#include "capture.hpp"
#include "editor.hpp"
#include "host-hooks.hpp"
#include "output-config.hpp"
#include "overlay-chrome.hpp"
#include "overlay-surface.hpp"
#include "pin-file.hpp"
#include "pin.hpp"

#include <QApplication>
#include <QFile>
#include <QFileInfo>
#include <QImageReader>
#include <QPainter>
#include <QProcess>
#include <QScreen>
#include <QTextStream>
#include <QUrl>
#include <QtLogging>

#include <algorithm>
#include <memory>

namespace {
int failCapture(const QString &error) {
  const QString message = QStringLiteral("Screenshot failed: %1").arg(error);
  qCritical().noquote() << message;
  sendCaptureNotification(message);
  return 1;
}

QScreen *screenNamed(const QString &name) {
  const QList<QScreen *> screens = QGuiApplication::screens();
  const auto named = std::ranges::find(screens, name, &QScreen::name);
  return named != screens.end() ? *named : QGuiApplication::primaryScreen();
}

/// The windowed editor on the request's image file or the clipboard.
int runImageEditor(const CaptureRequest &request) {
  std::shared_ptr<PinSnapshotFile> pinDocument;
  if (request.pinDocument) {
    if (!PinSnapshotFile::isOwnedPath(*request.pinDocument)) {
      qCritical("Invalid pinned document");
      return 1;
    }
    pinDocument = std::make_shared<PinSnapshotFile>(*request.pinDocument);
    if (!pinDocument->isLocked()) {
      qCritical("Could not retain the pinned document");
      return 1;
    }
  }
  QImage image;
  OperationLog restoredLog;
  QString error;
  QString filePath;
  if (request.clipboardInput) {
    if (!loadClipboardImage(image, error)) {
      const QString message = QStringLiteral("Could not load clipboard image: %1").arg(error);
      qCritical().noquote() << message;
      sendCaptureNotification(message);
      return 1;
    }
  } else {
    filePath = QUrl(request.filePath).toLocalFile();
    if (filePath.isEmpty())
      filePath = request.filePath;
    if (!image.load(filePath)) {
      qCritical().noquote() << QStringLiteral("Could not load image: %1").arg(filePath);
      return 1;
    }
    const QString sidecar = operationLogPath(filePath);
    if (QFile::exists(sidecar) && !loadOperationLog(sidecar, restoredLog, error)) {
      qCritical().noquote() << QStringLiteral("Could not restore operation log: %1").arg(error);
      return 1;
    }
    // Private handoff files are ours once source and log are in memory.
    removeEditorHandoff(filePath, request.handoffToken);
  }
  CaptureData capture;
  describeFileCapture(capture, image, restoredLog);
  capture.monitor.name = request.handoffMonitor;
  const QSize preview = capture.previewSize;
  QScreen *screen = screenNamed(capture.monitor.name);

  CaptureEditor editor(std::move(capture), CaptureEditor::CaptureMode::File,
                       request.quickOutputMode, restoredLog);
  editor.setPinDocument(std::move(pinDocument));
  editor.setWindowedPresentation(true);
  editor.setWindowedBackdropOpaque(loadEditorWindowBackdropOpaque(defaultConfigPath()));
  editor.setWindowTitle(filePath.isEmpty()
                            ? QStringLiteral("OmaCap")
                            : QStringLiteral("OmaCap %1").arg(QFileInfo(filePath).fileName()));
  // Hug what is being annotated: a handed-off capture keeps its whole
  // monitor underneath its selection.
  const QSizeF selection = editor.currentSelection().size();
  const QSize hugged = selection.isEmpty() ? preview : selection.toSize();
  const int legendHeight =
      hotkeyLegendAnchoredSize(editorHotkeyEntries(), std::max(392, hugged.width() + 100))
          .height();
  editor.setMinimumSize(640, 420);
  editor.resize(editorWindowSize(hugged, screen->availableGeometry().size(), legendHeight));
  editor.show();
  editor.setFocus(Qt::ActiveWindowFocusReason);
  return QApplication::exec();
}

/// The picker on a frozen frame of the focused monitor, or straight to
/// output for a quick full-screen capture.
int runCapture(const CaptureRequest &request) {
  CaptureData capture;
  QString error;
  // A full-screen copy or save needs no picker, so no window list either.
  const bool instantOutput =
      request.captureMode == CaptureEditor::CaptureMode::Fullscreen &&
      request.quickOutputMode != QuickOutputMode::None &&
      request.quickOutputMode != QuickOutputMode::CopyAndPreview;
  if (!probeFocusedMonitor(capture.monitor, error) ||
      !captureMonitorPixels(capture.monitor, capture, !instantOutput, error))
    return failCapture(error);

  if (instantOutput) {
    const QSize native(qRound(capture.previewSize.width() * capture.monitor.scale),
                       qRound(capture.previewSize.height() * capture.monitor.scale));
    const QImage output =
        capture.monitor.scale <= 1.0 || capture.source.size() == native
            ? capture.source
            : renderCapture(capture, QRectF(QPointF(), capture.previewSize), {},
                            CaptureLook::plain());
    if (!quickOutput(output, request.quickOutputMode, error, capture.previewSize)) {
      qCritical().noquote() << error;
      return 1;
    }
    return 0;
  }

  QScreen *screen = screenNamed(capture.monitor.name);
  // Outlives the editor: a scroll panel still up when it closes hands the
  // keyboard back to the surface as it goes.
  std::unique_ptr<OverlaySurface> overlay;
  CaptureEditor editor(std::move(capture), request.captureMode,
                       request.quickOutputMode, {}, nullptr,
                       request.editorWindowMode);
  editor.setScreen(screen);
  editor.setGeometry(screen->geometry());
  overlay = OverlaySurface::attach(editor, screen);
  if (!overlay) {
    qCritical("Could not create the capture overlay");
    return 1;
  }
  editor.setOverlaySurface(overlay.get());
  editor.show();
  editor.setFocus(Qt::ActiveWindowFocusReason);
  return QApplication::exec();
}

/// Something screenshot-like: a window with a title bar and some text.
QImage selfCheckSource() {
  QImage source(640, 400, QImage::Format_ARGB32_Premultiplied);
  QPainter painter(&source);
  QLinearGradient sky(0, 0, 0, source.height());
  sky.setColorAt(0, QColor(0x1e, 0x3a, 0x5f));
  sky.setColorAt(1, QColor(0x0b, 0x13, 0x20));
  painter.fillRect(source.rect(), sky);
  painter.fillRect(QRect(40, 40, 560, 320), QColor(0xf4, 0xf1, 0xea));
  painter.fillRect(QRect(40, 40, 560, 36), QColor(0x2b, 0x2d, 0x31));
  painter.setPen(QColor(0x22, 0x22, 0x22));
  painter.setFont(annotationTextFont(5, TextFont::InterDisplay));
  painter.drawText(QRect(64, 100, 512, 40), Qt::AlignLeft, QStringLiteral("OmaCap self-check"));
  return source;
}
} // namespace

int runCaptureRequest(const CaptureRequest &request) {
  // What shared code launches (a saved preview, a pin, the editor from a
  // pin) runs in another OmaCap, as on Linux, until the in-process launcher
  // (T7) replaces this. Read here: Qt empties the path at teardown, and pin
  // workers may still launch then.
  setOmacapLauncher(
      [program = QCoreApplication::applicationFilePath()](const QStringList &arguments) {
        return !program.isEmpty() && QProcess::startDetached(program, arguments);
      });
  if (request.pin)
    return runPinnedCapture(request.pin->path, request.pin->lifetime);
  if (request.editingImage())
    return runImageEditor(request);
  return runCapture(request);
}

int runSelfCheck(const QString &path) {
  const auto fail = [&path](const QString &reason) {
    qCritical().noquote() << QStringLiteral("self-check failed (%1): %2").arg(path, reason);
    return 1;
  };
  CaptureData capture;
  capture.source = selfCheckSource();
  capture.previewSize = capture.source.size();
  capture.monitor.geometry = QRect(QPoint(), capture.previewSize);

  Annotation label;
  label.kind = Annotation::Kind::Text;
  label.id = 1;
  label.start = QPointF(70, 300);
  label.text = QStringLiteral("Neucha, bundled");
  label.color = QColor(0xe0, 0x3e, 0x52);
  label.size = 5;
  label.textFont = TextFont::Neucha;
  Annotation arrow;
  arrow.kind = Annotation::Kind::Arrow;
  arrow.id = 2;
  arrow.start = QPointF(420, 330);
  arrow.end = QPointF(540, 250);
  arrow.color = label.color;
  arrow.size = 6;
  const QVector<Annotation> annotations{label, arrow};
  CaptureLook look;
  look.backdrop = BackgroundStyle::Aurora;

  const QRectF selection(QPointF(), capture.previewSize);
  const QImage rendered = renderCapture(capture, selection, annotations, look);
  const CaptureLayout layout =
      captureLayout(selection.size(), annotations, CanvasBoundaryMode::Framed, look);
  if (rendered.size() != layout.canvas.size().toSize())
    return fail(QStringLiteral("rendered %1x%2, the layout is %3x%4")
                    .arg(rendered.width())
                    .arg(rendered.height())
                    .arg(layout.canvas.width())
                    .arg(layout.canvas.height()));
  QString error;
  if (!savePngFile(rendered, path, error))
    return fail(error);

  const QImage written = QImageReader(path).read();
  if (written.size() != rendered.size())
    return fail(QStringLiteral("the PNG did not read back at %1x%2")
                    .arg(rendered.width())
                    .arg(rendered.height()));
  if (written.convertToFormat(QImage::Format_ARGB32) !=
      rendered.convertToFormat(QImage::Format_ARGB32))
    return fail(QStringLiteral("the PNG's pixels differ from the render"));
  // The card's centre, clear of the layers, is the screenshot's own pixel.
  const QPoint centre = selection.center().toPoint();
  if (std::ranges::any_of(annotations, [&](const Annotation &layer) {
        return annotationPaintedBounds(layer).contains(centre);
      }))
    return fail(QStringLiteral("a layer covers the card's centre"));
  const QPoint inCard = centre - layout.canvas.topLeft().toPoint();
  if (written.pixel(inCard) != capture.source.pixel(centre))
    return fail(QStringLiteral("the card is not where the layout puts it: %1 at %2,%3, "
                               "the screenshot has %4")
                    .arg(QColor::fromRgba(written.pixel(inCard)).name(QColor::HexArgb))
                    .arg(inCard.x())
                    .arg(inCard.y())
                    .arg(QColor::fromRgba(capture.source.pixel(centre)).name(QColor::HexArgb)));

  QTextStream(stdout) << QStringLiteral("self-check: wrote %1 (%2x%3)\n")
                             .arg(path)
                             .arg(written.width())
                             .arg(written.height());
  return 0;
}

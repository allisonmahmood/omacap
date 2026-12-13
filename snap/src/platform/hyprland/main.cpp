/** @fileoverview snapMain on Hyprland: the command line, the single-instance
 *  lock, and the capture overlay as a layer surface or a compositor window. */
#include <QFutureWatcher>
#include <QtConcurrent/QtConcurrentRun>
#include "capture.hpp"
#include "capture-request.hpp"
#include "snap-main.hpp"
#include "chrome-theme.hpp"
#include "cli-path.hpp"
#include "editor.hpp"
#include "instance-lock.hpp"
#include "output-config.hpp"
#include "overlay-chrome.hpp"
#include "overlay-dismissal.hpp"
#include "overlay-surface.hpp"
#include "pin.hpp"
#include "pin-file.hpp"
#include "platform.hpp"
#include "recent-snaps.hpp"
#include "recording-state.hpp"
#include "startup-timing.hpp"

#include <QFileInfo>
#include <QImageReader>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QTimer>
#include <QApplication>

#include <algorithm>
#include <memory>
#include <QCommandLineOption>
#include <QCommandLineParser>
#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QLockFile>
#include <QScreen>
#include <QSocketNotifier>
#include <QUrl>

#include <csignal>
#include <optional>
#include <cerrno>
#include <sys/socket.h>
#include <unistd.h>

namespace {
class PosixSignalNotifier final : public QObject {
public:
  explicit PosixSignalNotifier(QObject *parent = nullptr) : QObject(parent) {
    if (::socketpair(AF_UNIX, SOCK_DGRAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0,
                     fds_) != 0)
      return; // Default signal disposition stays in effect.
    signalFd_ = fds_[0];

    struct sigaction sa{};
    sa.sa_handler = [](int) {
      const int savedErrno = errno;
      const char byte = 1;
      const int fd = signalFd_;
      if (fd >= 0)
        static_cast<void>(::write(fd, &byte, sizeof(byte)));
      errno = savedErrno;
    };
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = SA_RESTART;
    sigintInstalled_ = ::sigaction(SIGINT, &sa, &previousSigint_) == 0;
    sigtermInstalled_ = ::sigaction(SIGTERM, &sa, &previousSigterm_) == 0;
    if (!sigintInstalled_ && !sigtermInstalled_) {
      closeSockets();
      return;
    }

    notifier_ = new QSocketNotifier(fds_[1], QSocketNotifier::Read, this);
    connect(notifier_, &QSocketNotifier::activated, this, [this] {
      notifier_->setEnabled(false);
      char bytes[32];
      while (::read(fds_[1], bytes, sizeof(bytes)) > 0) {
      }
      QCoreApplication::quit();
    });
  }

  ~PosixSignalNotifier() override {
    if (sigintInstalled_)
      ::sigaction(SIGINT, &previousSigint_, nullptr);
    if (sigtermInstalled_)
      ::sigaction(SIGTERM, &previousSigterm_, nullptr);
    closeSockets();
  }

private:
  void closeSockets() {
    signalFd_ = -1;
    for (int &fd : fds_) {
      if (fd >= 0) {
        ::close(fd);
        fd = -1;
      }
    }
  }

  static inline int fds_[2]{-1, -1};
  static inline volatile sig_atomic_t signalFd_ = -1;
  struct sigaction previousSigint_{};
  struct sigaction previousSigterm_{};
  bool sigintInstalled_ = false;
  bool sigtermInstalled_ = false;
  QSocketNotifier *notifier_ = nullptr;
};
// All compositor IPC runs on a worker, including the pre-map rules. A
// missing or wedged hyprctl is bounded and never stalls a visible editor.
QByteArray hyprctlOutput(const QStringList &arguments) {
  QProcess process;
  process.start(QStringLiteral("hyprctl"), arguments);
  if (!process.waitForFinished(500)) {
    process.kill();
    process.waitForFinished(500);
    return {};
  }
  if (process.exitStatus() != QProcess::NormalExit || process.exitCode() != 0)
    return {};
  return process.readAllStandardOutput();
}

} // namespace

int snapMain(int argc, char **argv) {
  startupTimingMark("entered main");
  QCoreApplication::setApplicationName(QStringLiteral("turin"));
  QCoreApplication::setApplicationVersion(QString::fromLatin1(TURIN_VERSION));
  // Resolve editor presentation before Qt consumes its own command-line flags.
  QStringList rawArguments;
  for (int index = 0; index < argc; ++index)
    rawArguments.push_back(QString::fromLocal8Bit(argv[index]));
  QCommandLineParser startupParser;
  configureCaptureCommandLine(startupParser, true);
  const bool startupParsed = startupParser.parse(rawArguments);
  const bool windowedEditorProcess = startupParsed &&
      windowedEditorRequested(startupParser, loadEditorWindowMode(defaultConfigPath()));
  // Window::get below gives only the capture surface a layer-shell role.
  // Dialogs and pinned windows keep Qt's normal xdg-shell integration.
  qunsetenv("QT_WAYLAND_SHELL_INTEGRATION");
  // Omarchy exports QT_QPA_PLATFORMTHEME=gtk3 session-wide. Honouring it
  // loads the qgtk3 plugin, which initialises GTK inside this process
  // (measured 81-112 ms of QApplication construction, plus ~20-24 MiB of
  // RSS) for hand-painted chrome and Qt's own file chooser.
  // Qt's built-in generic theme is all it needs, so select it by name
  // (an empty value would let Qt pick a theme from XDG_CURRENT_DESKTOP
  // instead). The chrome font is pinned in chromeFont() rather than taken
  // from the theme. `-platformtheme gtk3` on the command line still
  // overrides this for debugging.
  qputenv("QT_QPA_PLATFORMTHEME", "generic");
  QGuiApplication::setDesktopFileName(QStringLiteral("turin"));
  QApplication application(argc, argv);
  startupTimingMark("QApplication constructed");
  // With the external desktop theme bypassed, Qt's default font would be
  // generic "Sans Serif 9"; pin what the theme used to install before any
  // widget is created, so painter/widget default-font text keeps its size and
  // face.
  QApplication::setFont(chromeDefaultFont());

  // A stitched scroll capture (or any tall pinned image) exceeds Qt's default
  // 256 MB image-decode allocation limit; lift it so --file/--pin can open it.
  QImageReader::setAllocationLimit(0);
  PosixSignalNotifier signalNotifier(&application);

  QCommandLineParser parser;
  configureCaptureCommandLine(parser);
  parser.process(application);
  startupTimingMark("command line parsed");
  // After parsing: --help and --version exit() at once, which must not race
  // the theme loader's worker thread.
  initializeChromeTheme(chromeMode(), omarchyThemeDirectory());

  auto resolved = resolveCaptureRequest(parser);
  if (!resolved) {
    qCritical().noquote() << resolved.error().message;
    return resolved.error().exitCode;
  }
  const CaptureRequest &request = *resolved;
  // Qt appends an explicit display name to window titles. Hyprland must
  // see the exact pin title for both window rules and stack placement.
  if (request.pin)
    return runPinnedCapture(request.pin->path, request.pin->lifetime);
  application.setApplicationDisplayName(QStringLiteral("Turin"));
  const QString &filePath = request.filePath;
  const QuickOutputMode quickOutputMode = request.quickOutputMode;
  const bool editingImage = request.editingImage();
  CaptureEditor::CaptureMode captureMode = request.captureMode;
  startupTimingMark("options resolved");
  if (!loadCaptureFonts())
    return 1;
  startupTimingMark("capture font loaded");
  application.setQuitOnLastWindowClosed(true);

  const QString runtime = secureRuntimeDirectory();
  startupTimingMark("runtime directory ready");
  if (runtime.isEmpty()) {
    qCritical() << "Could not create private runtime directory";
    return 1;
  }
  // Separate from the video process's lock: a second capture SIGTERMs
  // whoever holds this one.
  QLockFile instanceLock(
      QDir(runtime).filePath(QStringLiteral("capture.lock")));
  // Every capture, quick output included, dismisses a running overlay instead
  // of starting a second one: a late capture would otherwise photograph that overlay.
  // Editing an image always takes over so the requested editor can open.
  const InstanceLockResult lockResult = acquireInstanceLock(
      instanceLock, editingImage ? InstanceMode::EditFile
                                 : InstanceMode::Capture);
  startupTimingMark("instance lock acquired");
  if (lockResult.signalledPid != 0)
    qInfo().noquote() << QStringLiteral("Asked the running Turin overlay (pid %1) to "
                                        "quit")
                             .arg(lockResult.signalledPid);
  if (!lockResult.proceed) {
    if (!lockResult.error.isEmpty())
      qCritical().noquote() << lockResult.error;
    return lockResult.exitCode;
  }

  CaptureData capture;
  OperationLog restoredLog;
  QString error;
  std::shared_ptr<PinSnapshotFile> pinDocument;
  if (request.pinDocument) {
    const QString &path = *request.pinDocument;
    if (!editingImage || !PinSnapshotFile::isOwnedPath(path)) {
      qCritical("Invalid pinned document");
      return 1;
    }
    pinDocument = std::make_shared<PinSnapshotFile>(path);
    if (!pinDocument->isLocked()) {
      qCritical("Could not retain the pinned document");
      return 1;
    }
  }
  if (editingImage) {
    QImage image;
    QString inputName;
    if (request.clipboardInput) {
      if (!loadClipboardImage(image, error)) {
        const QString message =
            QStringLiteral("Could not load clipboard image: %1").arg(error);
        qCritical().noquote() << message;
        sendCaptureNotification(message);
        return 1;
      }
      inputName = QStringLiteral("clipboard image");
    } else {
      QString localFile = QUrl(filePath).toLocalFile();
      if (localFile.isEmpty())
        localFile = filePath;
      image.load(localFile);
      if (image.isNull()) {
        qCritical().noquote()
            << QStringLiteral("Could not load image: %1").arg(filePath);
        return 1;
      }
      inputName = localFile;
      const QString sidecar = operationLogPath(localFile);
      if (QFile::exists(sidecar) &&
          !loadOperationLog(sidecar, restoredLog, error)) {
        qCritical().noquote()
            << QStringLiteral("Could not restore operation log: %1").arg(error);
        return 1;
      }
      // Ownership of private handoff files ends once both source and log
      // are in memory. Ordinary user files are excluded by the helper.
      removeEditorHandoff(localFile, request.handoffToken);
    }
    describeFileCapture(capture, image, restoredLog);
    capture.monitor.name = request.handoffMonitor;
    captureMode = CaptureEditor::CaptureMode::File;
    qInfo().noquote() << QStringLiteral("Opened %1 for annotation (%2x%3)")
                             .arg(inputName)
                             .arg(image.width())
                             .arg(image.height());
  } else if (!probeFocusedMonitor(capture.monitor, error)) {
    qCritical().noquote() << error;
    sendCaptureNotification(QStringLiteral("Screenshot failed: %1").arg(error));
    return 1;
  }
  startupTimingMark(editingImage ? "input image prepared"
                                 : "focused monitor probed");

  // Grab the output before the layer exists. ext-image-copy-capture waits for
  // a composited frame, so mapping the dim overlay first photographs the veil.
  const bool instantFullscreenOutput =
      !editingImage && captureMode == CaptureEditor::CaptureMode::Fullscreen &&
      quickOutputMode != QuickOutputMode::None &&
      quickOutputMode != QuickOutputMode::CopyAndPreview;
  if (!editingImage &&
      !captureMonitorPixels(capture.monitor, capture,
                            !instantFullscreenOutput, error)) {
    qCritical().noquote() << error;
    sendCaptureNotification(QStringLiteral("Screenshot failed: %1").arg(error));
    return 1;
  }
  startupTimingMark(editingImage ? "pixel capture skipped"
                                 : "monitor pixels captured");

  if (instantFullscreenOutput) {
    QString outputError;
    const QSize expectedSize(
        qRound(capture.previewSize.width() * capture.monitor.scale),
        qRound(capture.previewSize.height() * capture.monitor.scale));
    const QImage output = capture.monitor.scale <= 1.0 ||
                                  capture.source.size() == expectedSize
                              ? capture.source
                              : renderCapture(capture,
                                              QRectF(QPointF(), capture.previewSize), {},
                                              CaptureLook::plain());
    if (!quickOutput(output, quickOutputMode, outputError, capture.previewSize)) {
      qCritical().noquote() << outputError;
      return 1;
    }
    return 0;
  }

  QScreen *targetScreen = platformScreenForMonitor(capture.monitor);
  if (editingImage && !targetScreen) {
    // Files and clipboard images can have no handoff, or a disconnected
    // output. Keep the image's own geometry and scale.
    MonitorInfo focused;
    if (probeFocusedMonitor(focused, error)) {
      capture.monitor.name = focused.name;
      targetScreen = platformScreenForMonitor(focused);
    }
  }
  if (!targetScreen)
    targetScreen = QGuiApplication::primaryScreen();

  if (!editingImage) {
    qInfo().noquote() << QStringLiteral(
                             "Captured %1 workspace %2 with %3 selectable "
                             "windows")
                             .arg(capture.monitor.name)
                             .arg(capture.monitor.workspaceId)
                             .arg(capture.windows.size());
  }

  const QSize editingPreview = capture.previewSize;
  // Outlives the editor: a scroll panel still up when it closes hands the
  // keyboard back to the surface as it goes.
  std::unique_ptr<OverlaySurface> overlay;
  CaptureEditor editor(std::move(capture), captureMode, quickOutputMode,
                       restoredLog, nullptr,
                       request.editorWindowMode && !editingImage);
  // A recording that starts while the editor is open (from the video side)
  // must not show any of it: the editor, a chooser, a message box over that.
  // They come back when it ends. The marker may have appeared since the
  // check above, before the watcher.
  RecordingWatcher recording;
  const RecordingConcealment concealment(recording);
  editor.setPinDocument(std::move(pinDocument));
  if (request.recordPicker)
    editor.setRecordMode(true);
  startupTimingMark("CaptureEditor constructed");
  editor.setScreen(targetScreen);
  if (windowedEditorProcess && editingImage) {
    // An ordinary compositor window: the compositor manages it, and its own
    // float toggle works either way. The overlay chrome carries over
    // unchanged; only the surface role differs.
    editor.setWindowedPresentation(true);
    editor.setWindowedBackdropOpaque(
        loadEditorWindowBackdropOpaque(defaultConfigPath()));
    editor.setWindowTitle(
        filePath.isEmpty() ? QStringLiteral("turin")
                           : QStringLiteral("turin %1")
                                 .arg(QFileInfo(filePath).fileName()));
    // Size to the visible selection, not the pristine canvas: a handed-off
    // capture keeps its whole monitor underneath, but the window should hug
    // what is actually being annotated.
    const QSizeF selectionSize = editor.currentSelection().size();
    const QSize hugged =
        selectionSize.isEmpty() ? editingPreview : selectionSize.toSize();
    // The guide band's height depends on how wide the card may be, so
    // measure it at the width this window will have.
    const int legendHeight =
        hotkeyLegendAnchoredSize(editorHotkeyEntries(),
                                 std::max(392, hugged.width() + 100))
            .height();
    const QSize naturalSize =
        editorWindowSize(hugged, targetScreen->availableGeometry().size(),
                         legendHeight);
    // A hard floor clamps interactive floating resizes where the toolbar
    // still reads; a tiled window's compositor overrides the hint, and
    // that path is accepted as the tiled look.
    editor.setMinimumSize(640, 420);
    editor.resize(naturalSize);
    // Both rules registered before the window maps, so the compositor
    // floats, centers, and keeps it opaque from the first frame instead of
    // tiling briefly and popping out.
    const bool floatingWindow = loadEditorWindowFloating(defaultConfigPath());
    auto *rules = new QFutureWatcher<void>(&editor);
    QObject::connect(rules, &QFutureWatcher<void>::finished, &editor,
                     [&editor, rules, floatingWindow, naturalSize] {
      rules->deleteLater();
      editor.show();
      editor.setFocus(Qt::ActiveWindowFocusReason);
      if (!floatingWindow)
        return;
      auto *settle = new QTimer(&editor);
      settle->setInterval(50);
      settle->setSingleShot(true);
      auto *probe = new QFutureWatcher<bool>(&editor);
      QObject::connect(probe, &QFutureWatcher<bool>::finished, &editor,
                       [probe, settle, attempts = 0]() mutable {
        if (!probe->result() && ++attempts < 10)
          settle->start();
        else {
          settle->deleteLater();
          probe->deleteLater();
        }
      });
      const auto placementApplied = std::make_shared<bool>(false);
      QObject::connect(settle, &QTimer::timeout, &editor, [probe, naturalSize, placementApplied] {
        const qint64 pid = QCoreApplication::applicationPid();
        probe->setFuture(QtConcurrent::run([pid, naturalSize, placementApplied] {
          const QJsonArray clients = QJsonDocument::fromJson(
              hyprctlOutput({QStringLiteral("-j"), QStringLiteral("clients")})).array();
          for (const QJsonValue &value : clients) {
            const QJsonObject client = value.toObject();
            if (client.value(QStringLiteral("pid")).toInteger() != pid)
              continue;
            const bool floating = client.value(QStringLiteral("floating")).toBool();
            const QJsonArray size = client.value(QStringLiteral("size")).toArray();
            const bool sized = size.size() == 2 &&
                std::abs(size.at(0).toInt() - naturalSize.width()) <= 1 &&
                std::abs(size.at(1).toInt() - naturalSize.height()) <= 1;
            if (*placementApplied && floating && sized)
              return true;
            const QString selector = QStringLiteral("window = \"pid:%1\"").arg(pid);
            const auto dispatch = [](const QString &command) {
              return hyprctlOutput({QStringLiteral("dispatch"), command}).trimmed() == "ok";
            };
            if (!floating && !dispatch(QStringLiteral("hl.dsp.window.float({ %1 })").arg(selector)))
              return false;
            if (!dispatch(QStringLiteral("hl.dsp.window.resize({ x = %1, y = %2, relative = false, %3 })")
                              .arg(naturalSize.width()).arg(naturalSize.height()).arg(selector)) ||
                !dispatch(QStringLiteral("hl.dsp.window.center({ %1 })").arg(selector)))
              return false;
            *placementApplied = true;
            // A successful command precedes the compositor's state update.
            // Probe again rather than treating dispatch as confirmed placement.
            return false;
          }
          return false;
        }));
      });
      settle->start();
    });
    rules->setFuture(QtConcurrent::run([floatingWindow] {
      hyprctlOutput({QStringLiteral("eval"), editorFloatRuleScript(floatingWindow)});
      hyprctlOutput({QStringLiteral("eval"),
                     QStringLiteral("hl.window_rule({ name = \"turin-editor-opaque\", "
                                    "match = { title = \"^turin( .+)?$\" }, opacity = 1 })")});
    }));
    const int result = application.exec();
    // The closed editor may still be retaining its recent document. A fresh
    // capture must not mistake that background save for an active overlay.
    editor.hide();
    instanceLock.unlock();
    return result;
  }
  editor.setGeometry(targetScreen->geometry());
  overlay = OverlaySurface::attach(editor, targetScreen);
  if (!overlay) {
    qCritical() << "Could not create capture overlay layer";
    return 1;
  }
  editor.setOverlaySurface(overlay.get());
  OverlayDismissal overlayDismissal(editor);
  startupTimingMark("layer surface configured");
  editor.show();
  editor.setFocus(Qt::ActiveWindowFocusReason);
  startupTimingMark("show requested; entering event loop");

  const int result = application.exec();
  editor.hide();
  instanceLock.unlock();
  return result;
}

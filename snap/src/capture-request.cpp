/** @fileoverview Resolves OmaCap's command line (capture-request.hpp). */
#include "capture-request.hpp"

#include "cli-path.hpp"
#include "output-config.hpp"
#include "platform-traits.hpp"
#include "recording-state.hpp"

#include <QCommandLineParser>
#include <QStringList>
#include <QUrl>

std::expected<CaptureRequest, CaptureRequestError>
resolveCaptureRequest(const QCommandLineParser &parser) {
  using Mode = CaptureEditor::CaptureMode;
  const auto refuse = [](QString message, int exitCode = 2) {
    return std::unexpected(CaptureRequestError{std::move(message), exitCode});
  };
  // What the platform cannot do is refused before anything else, so no path
  // (a pin included) quietly drops the option. The positional scroll target
  // is refused once positionals resolve, below.
  if (!kPlatformRecord && parser.isSet(QStringLiteral("record-picker")))
    return refuse(QStringLiteral("Recording is not available on this platform"));
  if (!kPlatformScrollCapture && parser.isSet(QStringLiteral("scroll")))
    return refuse(QStringLiteral("Scroll capture is not available on this platform"));

  CaptureRequest request;
  request.filePath = parser.value(QStringLiteral("file"));
  request.clipboardInput = parser.isSet(QStringLiteral("clipboard"));

  const QString editorModeArg = parser.value(QStringLiteral("editor")).trimmed().toLower();
  if (!editorModeArg.isEmpty() &&
      editorModeArg != QStringLiteral("window") &&
      editorModeArg != QStringLiteral("overlay"))
    return refuse(QStringLiteral("--editor takes window or overlay"));
  request.editorWindowMode =
      editorModeArg == QStringLiteral("window") ||
      (editorModeArg.isEmpty() && loadEditorWindowMode(defaultConfigPath()));

  if (parser.isSet(QStringLiteral("copy")) && parser.isSet(QStringLiteral("save")))
    request.quickOutputMode = QuickOutputMode::Both;
  else if (parser.isSet(QStringLiteral("copy")))
    request.quickOutputMode = QuickOutputMode::Copy;
  else if (parser.isSet(QStringLiteral("save")))
    request.quickOutputMode = QuickOutputMode::Save;

  int requestedModes = parser.isSet(QStringLiteral("capture-fullscreen")) +
                       parser.isSet(QStringLiteral("capture-window")) +
                       parser.isSet(QStringLiteral("capture-region")) +
                       parser.isSet(QStringLiteral("scroll"));
  if (parser.isSet(QStringLiteral("capture-fullscreen")))
    request.captureMode = Mode::Fullscreen;
  else if (parser.isSet(QStringLiteral("capture-window")))
    request.captureMode = Mode::Window;
  else if (parser.isSet(QStringLiteral("scroll")))
    request.captureMode = Mode::Scroll;
  else if (parser.isSet(QStringLiteral("capture-region")))
    request.captureMode = Mode::Region;

  const QStringList positional = parser.positionalArguments();
  if (parser.isSet(QStringLiteral("pin")) || parser.isSet(QStringLiteral("preview"))) {
    if (!request.filePath.isEmpty() || request.clipboardInput || requestedModes > 0 ||
        !positional.isEmpty() || request.quickOutputMode != QuickOutputMode::None ||
        (parser.isSet(QStringLiteral("pin")) && parser.isSet(QStringLiteral("preview"))))
      return refuse(QStringLiteral("Pinned mode cannot be combined with capture or edit targets"));
    const bool preview = parser.isSet(QStringLiteral("preview"));
    const QString target = parser.value(preview ? QStringLiteral("preview") : QStringLiteral("pin"));
    QString pinPath = QUrl(target).toLocalFile();
    if (pinPath.isEmpty())
      pinPath = target;
    request.pin = CaptureRequest::Pin{
        pinPath, preview ? PinLifetime::Timed : PinLifetime::Persistent};
    return request;
  }
  if (positional.size() > 1)
    return refuse(QStringLiteral("Only one capture target may be specified"));
  // Pins and previews hide themselves during a recording; nothing else of
  // the screenshot side may appear in one.
  if (recordingInProgress())
    return refuse(QStringLiteral("OmaCap is recording; stop the recording first"), 1);
  if (!positional.isEmpty()) {
    const QString localTarget = resolveLocalImagePath(positional.first());
    if (request.filePath.isEmpty() && !localTarget.isEmpty()) {
      request.filePath = localTarget;
    } else {
      ++requestedModes;
      const QString mode = positional.first();
      if (mode == QStringLiteral("fullscreen"))
        request.captureMode = Mode::Fullscreen;
      else if (mode == QStringLiteral("windows") ||
               mode == QStringLiteral("window"))
        request.captureMode = Mode::Window;
      else if (mode == QStringLiteral("smart"))
        request.captureMode = Mode::Smart;
      else if (mode == QStringLiteral("region"))
        request.captureMode = Mode::Region;
      else if (mode == QStringLiteral("scroll"))
        request.captureMode = Mode::Scroll;
      else
        return refuse(QStringLiteral("Unknown capture target: %1").arg(mode));
    }
  }
  if (request.filePath.isEmpty() && requestedModes > 1)
    return refuse(QStringLiteral("Capture mode options are mutually exclusive"));
  if (!request.filePath.isEmpty() && requestedModes > 0)
    return refuse(QStringLiteral("An image file cannot be combined with a capture mode"));
  if (request.clipboardInput && (!request.filePath.isEmpty() || requestedModes > 0))
    return refuse(QStringLiteral("Clipboard input cannot be combined with another target"));
  if (!kPlatformScrollCapture && request.captureMode == Mode::Scroll)
    return refuse(QStringLiteral("Scroll capture is not available on this platform"));
  // Record mode picks an area for the video process; it captures nothing.
  request.recordPicker = parser.isSet(QStringLiteral("record-picker"));
  if (request.recordPicker &&
      (request.editingImage() || requestedModes > 0 ||
       request.quickOutputMode != QuickOutputMode::None))
    return refuse(QStringLiteral("--record-picker cannot be combined with a "
                                 "capture, an image or quick output"));
  if (request.editingImage() && request.quickOutputMode != QuickOutputMode::None)
    return refuse(QStringLiteral("Quick output options cannot be combined with an image input"));
  if (!request.editingImage() && request.quickOutputMode == QuickOutputMode::None &&
      !parser.isSet(QStringLiteral("editor")))
    request.quickOutputMode = QuickOutputMode::CopyAndPreview;

  if (parser.isSet(QStringLiteral("pin-document")))
    request.pinDocument = parser.value(QStringLiteral("pin-document"));
  request.handoffToken = parser.value(QStringLiteral("handoff-token"));
  request.handoffMonitor = parser.value(QStringLiteral("handoff-monitor"));
  // Unreadable is unknown: the monitor is then found by name.
  request.handoffDisplay = parser.value(QStringLiteral("handoff-display")).toUInt();
  return request;
}

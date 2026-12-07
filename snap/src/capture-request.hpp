/** @fileoverview What OmaCap's command line asks the screenshot side to do,
 *  resolved the same way on every platform. */
#pragma once

#include "capture.hpp"
#include "editor.hpp"
#include "pin.hpp"

#include <QString>

#include <expected>
#include <optional>

class QCommandLineParser;

/// The command line's options, checked against each other.
struct CaptureRequest {
  /// --pin or --preview: show `path` pinned and do nothing else.
  struct Pin {
    QString path;
    PinLifetime lifetime;
  };
  std::optional<Pin> pin;
  /// The image to edit, from --file or a positional path; empty for none.
  QString filePath;
  bool clipboardInput = false;
  /// --editor window, or the configured default when --editor is absent.
  bool editorWindowMode = false;
  QuickOutputMode quickOutputMode = QuickOutputMode::None;
  CaptureEditor::CaptureMode captureMode = CaptureEditor::CaptureMode::Smart;
  /// --record-picker: pick an area for the video process.
  bool recordPicker = false;
  /// --pin-document, when given; checked once the instance lock is held.
  std::optional<QString> pinDocument;
  QString handoffToken;
  QString handoffMonitor;
  /// MonitorInfo::displayId of the handoff monitor, which tells twins of
  /// that name apart; 0 for unknown (always on Linux).
  quint32 handoffDisplay = 0;

  [[nodiscard]] bool editingImage() const {
    return clipboardInput || !filePath.isEmpty();
  }
};

/// Why the command line was refused, and the exit code that says so.
struct CaptureRequestError {
  QString message;
  int exitCode = 2;
};

/// Resolves a processed `parser` (configureCaptureCommandLine) into one
/// request. Refuses conflicting options, what the platform cannot do
/// (platform-traits.hpp), and anything but a pin while a recording is in
/// progress.
[[nodiscard]] std::expected<CaptureRequest, CaptureRequestError>
resolveCaptureRequest(const QCommandLineParser &parser);

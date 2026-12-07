#include "mac-platform-smoke.hpp"

#include "capture-request.hpp"
#include "capture.hpp"
#include "cli-path.hpp"
#include "editor.hpp"
#include "output-config.hpp"
#include "platform-traits.hpp"
#include "video-ipc.h"

#include <QApplication>
#include <QCommandLineParser>
#include <QDir>
#include <QEnterEvent>
#include <QFile>
#include <QFileInfo>
#include <QScopeGuard>
#include <QTemporaryDir>
#include <QtEnvironmentVariables>
#include <QtTest/QTest>

#include <sys/stat.h>

#include <utility>

static_assert(!kPlatformRecord && !kPlatformScrollCapture);
static_assert(kPlatformWindowModifier == Qt::ControlModifier);

namespace {
bool checkKeyText(QString &error) {
  const std::pair<QString, QString> cases[] = {
      {QStringLiteral("Ctrl+Shift+S"), QStringLiteral(u"⌘⇧S")},
      {QStringLiteral("Redo · Ctrl+Shift+Z / Ctrl+Y"), QStringLiteral(u"Redo · ⌘⇧Z / ⌘Y")},
      {QStringLiteral("Close · X / Super+W / Esc"), QStringLiteral(u"Close · X / ⌘W / Esc")},
      {QStringLiteral("Alt+wheel smoothing"), QStringLiteral(u"⌥wheel smoothing")},
      {QStringLiteral("Ctrl+0 fits"), QStringLiteral(u"⌘0 fits")},
      {QStringLiteral("Cut out a band · Ctrl inserts"), QStringLiteral(u"Cut out a band · ⌘ inserts")},
      {QStringLiteral("Shift snaps 45°"), QStringLiteral(u"⇧ snaps 45°")},
      {QStringLiteral("Alternate · Shifted · Supersize · noCtrl+X"),
       QStringLiteral("Alternate · Shifted · Supersize · noCtrl+X")},
      {QString(), QString()},
  };
  for (const auto &[text, expected] : cases) {
    if (const QString shown = platformKeyText(text); shown != expected) {
      error = QStringLiteral("platformKeyText(\"%1\") is \"%2\", expected \"%3\"")
                  .arg(text, shown, expected);
      return false;
    }
  }
  return true;
}

bool checkPaths(QString &error) {
  const QString state = qEnvironmentVariable("OMACAP_STATE_DIR");
  const QString runtime = qEnvironmentVariable("OMACAP_RUNTIME_DIR");
  if (state.isEmpty() || runtime.isEmpty()) {
    error = QStringLiteral("OMACAP_STATE_DIR and OMACAP_RUNTIME_DIR must be set");
    return false;
  }
  if (platformStateRoot() != state || platformConfigRoot() != state ||
      defaultConfigPath() != state + QStringLiteral("/omacap/omacap.conf")) {
    error = QStringLiteral("State or config ignores OMACAP_STATE_DIR: %1, %2")
                .arg(platformStateRoot(), defaultConfigPath());
    return false;
  }
  // mac-main.cpp saved the plain look before any suite ran.
  if (!QFileInfo::exists(state + QStringLiteral("/omacap/capture.ini"))) {
    error = QStringLiteral("The remembered look is not under the state root");
    return false;
  }

  // Unset, state and config go to Application Support, never Preferences.
  // Only paths are computed here; nothing is created.
  {
    qunsetenv("OMACAP_STATE_DIR");
    const auto restore = qScopeGuard([&state] { qputenv("OMACAP_STATE_DIR", state.toUtf8()); });
    const QString support = QDir::homePath() + QStringLiteral("/Library/Application Support");
    if (platformStateRoot() != support ||
        defaultConfigPath() != support + QStringLiteral("/omacap/omacap.conf")) {
      error = QStringLiteral("Default state or config is not in Application Support: %1, %2")
                  .arg(platformStateRoot(), defaultConfigPath());
      return false;
    }
  }

  const auto privateDirectory = [](const QString &path) {
    const QFileInfo info(path);
    return info.isDir() &&
           info.permissions() == (QFileDevice::ReadOwner | QFileDevice::WriteOwner |
                                  QFileDevice::ExeOwner | QFileDevice::ReadUser |
                                  QFileDevice::WriteUser | QFileDevice::ExeUser);
  };
  if (omacapRuntimeDir() != runtime || !privateDirectory(runtime)) {
    error = QStringLiteral("The runtime directory is not the private OMACAP_RUNTIME_DIR: %1")
                .arg(omacapRuntimeDir());
    return false;
  }
  const QString snap = secureRuntimeDirectory();
  if (snap != QDir(runtime).filePath(QStringLiteral("snap")) || !privateDirectory(snap)) {
    error = QStringLiteral("Screenshot working files are not private under the runtime "
                           "directory: %1")
                .arg(snap);
    return false;
  }
  return true;
}

/// The runtime directory fails closed: a symlink in its place is refused
/// rather than written through, and a missing or loose one ends up 0700.
bool checkRuntimeDirectorySafety(QString &error) {
  const QString runtime = qEnvironmentVariable("OMACAP_RUNTIME_DIR");
  const auto restore = qScopeGuard([&runtime] { qputenv("OMACAP_RUNTIME_DIR", runtime.toUtf8()); });
  QTemporaryDir scratch;
  if (!scratch.isValid()) {
    error = QStringLiteral("No temporary directory for the runtime checks");
    return false;
  }
  // A real directory (not a link to one), mode exactly 0700.
  const auto privateDirectory = [](const QString &path) {
    struct stat info{};
    return ::lstat(QFile::encodeName(path).constData(), &info) == 0 && S_ISDIR(info.st_mode) &&
           (info.st_mode & 07777) == S_IRWXU;
  };

  const QString target = scratch.filePath(QStringLiteral("elsewhere"));
  const QString link = scratch.filePath(QStringLiteral("linked"));
  if (!QDir().mkpath(target) || !QFile::link(target, link)) {
    error = QStringLiteral("Could not set up the symlinked runtime directory");
    return false;
  }
  qputenv("OMACAP_RUNTIME_DIR", link.toUtf8());
  if (const QString shown = omacapRuntimeDir(); !shown.isEmpty()) {
    error = QStringLiteral("A symlinked runtime directory was accepted: %1").arg(shown);
    return false;
  }
  // Nor may the refusal turn into the working directory's "snap".
  const bool relativeBefore = QFileInfo::exists(QStringLiteral("snap"));
  if (!secureRuntimeDirectory().isEmpty() ||
      QFileInfo::exists(QDir(target).filePath(QStringLiteral("snap"))) ||
      QFileInfo::exists(QStringLiteral("snap")) != relativeBefore) {
    error = QStringLiteral("Screenshot working files went through a refused runtime directory");
    return false;
  }

  const QString missing = scratch.filePath(QStringLiteral("missing/run"));
  qputenv("OMACAP_RUNTIME_DIR", missing.toUtf8());
  if (omacapRuntimeDir() != missing || !privateDirectory(missing) ||
      !privateDirectory(scratch.filePath(QStringLiteral("missing")))) {
    error = QStringLiteral("A missing runtime directory was not created 0700: %1")
                .arg(omacapRuntimeDir());
    return false;
  }

  const QString loose = scratch.filePath(QStringLiteral("loose"));
  if (!QDir().mkpath(loose) ||
      !QFile::setPermissions(loose, QFileDevice::ReadOwner | QFileDevice::WriteOwner |
                                        QFileDevice::ExeOwner | QFileDevice::ReadGroup |
                                        QFileDevice::ExeGroup | QFileDevice::ReadOther |
                                        QFileDevice::ExeOther)) {
    error = QStringLiteral("Could not set up the loose runtime directory");
    return false;
  }
  qputenv("OMACAP_RUNTIME_DIR", loose.toUtf8());
  if (omacapRuntimeDir() != loose || !privateDirectory(loose)) {
    error = QStringLiteral("A 0755 runtime directory was not tightened to 0700");
    return false;
  }
  return true;
}

/// Status hints read as macOS writes them, but what is interpolated into
/// them (a window title naming a file here) stays as it is.
bool checkStatusKeyText(QString &error) {
  const QString title = QStringLiteral("Alt+notes.png · Ctrl+Shift+S draft");
  CaptureData capture;
  capture.monitor.geometry = QRect(0, 0, 800, 600);
  capture.source = QImage(800, 600, QImage::Format_ARGB32_Premultiplied);
  capture.source.fill(QColor(QStringLiteral("#6480a0")));
  capture.previewSize = QSize(800, 600);
  capture.windows = {{{300, 150, 300, 300}, QStringLiteral("1"), title, QStringLiteral("preview")}};

  CaptureEditor editor(capture, CaptureEditor::CaptureMode::Window);
  editor.setSuppressSnapshots(true);
  editor.resize(800, 600);
  editor.show();
  QApplication::processEvents();
  QEnterEvent enter({60, 300}, {60, 300}, editor.mapToGlobal(QPoint(60, 300)));
  QApplication::sendEvent(&editor, &enter);
  QTest::keyClick(&editor, Qt::Key_Right, kPlatformWindowModifier);
  QApplication::processEvents();
  const QString wanted = title + QStringLiteral(u" · ⌘Arrows choose · Enter captures");
  if (editor.statusForTest() != wanted) {
    error = QStringLiteral("Window status is \"%1\", expected \"%2\"")
                .arg(editor.statusForTest(), wanted);
    return false;
  }
  return true;
}

/// What resolveCaptureRequest() makes of `arguments`: empty when it accepts
/// them, else the refusal.
QString refusal(const QStringList &arguments) {
  QCommandLineParser parser;
  configureCaptureCommandLine(parser);
  if (!parser.parse(QStringList{QStringLiteral("omacap")} + arguments))
    return parser.errorText();
  const auto request = resolveCaptureRequest(parser);
  return request ? QString() : request.error().message;
}

bool checkRefusals(QString &error) {
  for (const QStringList &arguments :
       {QStringList{QStringLiteral("--scroll")}, QStringList{QStringLiteral("scroll")},
        QStringList{QStringLiteral("--record-picker")},
        // A pin is no way around it.
        QStringList{QStringLiteral("--pin"), QStringLiteral("foo.png"),
                    QStringLiteral("--record-picker")},
        QStringList{QStringLiteral("--preview"), QStringLiteral("foo.png"),
                    QStringLiteral("--record-picker")},
        QStringList{QStringLiteral("--pin"), QStringLiteral("foo.png"),
                    QStringLiteral("--scroll")}}) {
    if (const QString refused = refusal(arguments);
        !refused.contains(QStringLiteral("not available on this platform"))) {
      error =
          QStringLiteral("macOS did not refuse \"%1\" as unavailable: %2")
              .arg(arguments.join(u' '), refused.isEmpty() ? QStringLiteral("accepted") : refused);
      return false;
    }
  }
  for (const QStringList &arguments :
       {QStringList{}, QStringList{QStringLiteral("--capture-region")},
        QStringList{QStringLiteral("fullscreen"), QStringLiteral("--copy")},
        QStringList{QStringLiteral("--pin"), QStringLiteral("foo.png")}}) {
    if (const QString refused = refusal(arguments); !refused.isEmpty()) {
      error = QStringLiteral("macOS refused \"%1\": %2").arg(arguments.join(u' '), refused);
      return false;
    }
  }
  return true;
}
} // namespace

bool runMacPlatformSmoke(QString &error) {
  return checkKeyText(error) && checkPaths(error) && checkRuntimeDirectorySafety(error) &&
         checkStatusKeyText(error) && checkRefusals(error);
}

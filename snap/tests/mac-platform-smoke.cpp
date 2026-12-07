#include "mac-platform-smoke.hpp"

#include "capture-request.hpp"
#include "capture.hpp"
#include "cli-path.hpp"
#include "output-config.hpp"
#include "platform-traits.hpp"
#include "video-ipc.h"

#include <QCommandLineParser>
#include <QDir>
#include <QFileInfo>
#include <QScopeGuard>
#include <QtEnvironmentVariables>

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
        QStringList{QStringLiteral("--record-picker")}}) {
    if (refusal(arguments).isEmpty()) {
      error = QStringLiteral("macOS accepted %1").arg(arguments.join(u' '));
      return false;
    }
  }
  for (const QStringList &arguments :
       {QStringList{}, QStringList{QStringLiteral("--capture-region")},
        QStringList{QStringLiteral("fullscreen"), QStringLiteral("--copy")}}) {
    if (const QString refused = refusal(arguments); !refused.isEmpty()) {
      error = QStringLiteral("macOS refused \"%1\": %2").arg(arguments.join(u' '), refused);
      return false;
    }
  }
  return true;
}
} // namespace

bool runMacPlatformSmoke(QString &error) {
  return checkKeyText(error) && checkPaths(error) && checkRefusals(error);
}

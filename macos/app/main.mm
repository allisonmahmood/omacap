/** @fileoverview OmaCap.app's entry point: Qt set up as the screenshot side
 *  expects, then the command line (app-host.hpp). */
#include "app-host.hpp"

#include "capture-request.hpp"
#include "capture.hpp"
#include "chrome-theme.hpp"
#include "cli-path.hpp"
#include "overlay-chrome.hpp"

#include <QApplication>
#include <QCommandLineOption>
#include <QCommandLineParser>
#include <QImageReader>
#include <QtLogging>

int main(int argc, char **argv) {
  QCoreApplication::setApplicationName(QStringLiteral("OmaCap"));
  QCoreApplication::setApplicationVersion(QString::fromLatin1(OMACAP_VERSION));
  QApplication application(argc, argv);
  // Chrome text uses the pinned fonts, never the system's.
  QApplication::setFont(chromeDefaultFont());
  // A stitched or otherwise tall image exceeds Qt's 256 MB decode limit.
  QImageReader::setAllocationLimit(0);

  QCommandLineParser parser;
  configureCaptureCommandLine(parser);
  const QCommandLineOption selfCheck(
      QStringLiteral("self-check"),
      QStringLiteral("Render a styled screenshot to PNG without a display, then exit."),
      QStringLiteral("png"));
  parser.addOption(selfCheck);
  parser.process(application);
  if (!loadCaptureFonts()) {
    qCritical("Could not load the bundled fonts");
    return 1;
  }
  if (parser.isSet(selfCheck))
    return runSelfCheck(parser.value(selfCheck));
  // After parsing: --help and --version exit() at once, which must not race
  // the theme loader's worker thread.
  initializeChromeTheme();

  const auto request = resolveCaptureRequest(parser);
  if (!request) {
    qCritical().noquote() << request.error().message;
    return request.error().exitCode;
  }
  return runCaptureRequest(*request);
}

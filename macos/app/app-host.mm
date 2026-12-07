/** @fileoverview app-host.hpp. OmaCap.app stays resident in the menu bar
 *  (LSUIElement): a command line, the global hotkey, the menu bar item,
 *  Finder's open requests and shared code's launchOmacap() all become
 *  CaptureRequests that one router runs in this process, one capture or
 *  editor session at a time. */
#include "app-host.hpp"

#include "capture.hpp"
#include "cli-path.hpp"
#include "editor.hpp"
#include "host-hooks.hpp"
#include "menu-bar.hpp"
#include "onboarding.hpp"
#include "output-config.hpp"
#include "overlay-chrome.hpp"
#include "overlay-surface.hpp"
#include "pin-file.hpp"
#include "pin.hpp"
#include "screen-permission.hpp"
#include "theme-bridge.hpp"
#include "video-ipc.h"

#include <QApplication>
#include <QCommandLineParser>
#include <QDeadlineTimer>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QFileOpenEvent>
#include <QImageReader>
#include <QJsonDocument>
#include <QJsonObject>
#include <QKeySequence>
#include <QLocalServer>
#include <QLocalSocket>
#include <QLockFile>
#include <QPainter>
#include <QPointer>
#include <QScreen>
#include <QSettings>
#include <QTextStream>
#include <QThread>
#include <QUrl>
#include <QtConcurrent/QtConcurrentRun>
#include <QtEnvironmentVariables>
#include <QtLogging>

#include <algorithm>
#include <array>
#include <atomic>
#include <cerrno>
#include <csignal>
#include <expected>
#include <functional>
#include <memory>
#include <optional>
#include <utility>
#include <vector>

// Carbon's AssertMacros would otherwise define check() and friends.
#define __ASSERT_MACROS_DEFINE_VERSIONS_WITHOUT_UNDERSCORES 0
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>

using namespace Qt::StringLiterals;

namespace {
/// What became of a request: under way, or why not and the exit code a
/// command line that sent it exits with.
using Outcome = std::expected<void, CaptureRequestError>;

/// Logs and shows why a request failed. The app has no terminal to print to,
/// so the user hears of it whichever way the request came.
std::unexpected<CaptureRequestError> fail(const QString &message, int exitCode = 1) {
  qCritical().noquote() << message;
  sendCaptureNotification(message);
  return std::unexpected(CaptureRequestError{message, exitCode});
}

/// Whether Qt draws through AppKit. Off it (the offscreen platform, as in
/// the checks) there is no NSApp to put in the Dock or activate.
bool onCocoa() { return QGuiApplication::platformName() == QLatin1String("cocoa"); }

void activateApp() {
  if (onCocoa())
    [NSApp activate];
}

/// Puts OmaCap in the Dock and ⌘-Tab while a windowed editor is up, so it
/// can be switched back to; the menu bar is enough otherwise.
void setInDock(bool inDock) {
  if (!onCocoa())
    return;
  const NSApplicationActivationPolicy policy =
      inDock ? NSApplicationActivationPolicyRegular : NSApplicationActivationPolicyAccessory;
  if (NSApp.activationPolicy != policy)
    [NSApp setActivationPolicy:policy];
}

QScreen *screenNamed(const QString &name) {
  const QList<QScreen *> screens = QGuiApplication::screens();
  const auto named = std::ranges::find(screens, name, &QScreen::name);
  return named != screens.end() ? *named : QGuiApplication::primaryScreen();
}

/// Resolves `arguments` (without the program) as OmaCap's command line.
/// Any thread.
std::expected<CaptureRequest, CaptureRequestError> requestFor(const QStringList &arguments) {
  QCommandLineParser parser;
  configureCaptureCommandLine(parser);
  if (!parser.parse(QStringList{u"OmaCap"_s} + arguments))
    return std::unexpected(CaptureRequestError{parser.errorText()});
  return resolveCaptureRequest(parser);
}

// The agent socket: one JSON object per line each way. A command line sends
// {"version", "request"?}, the request already resolved against its own
// working directory; without a request it only asks whether OmaCap runs. The
// app answers {"exitCode", "error"?} once the request is under way: the
// picker up, the editor open, a quick capture written.

/// `path` made absolute against this process's working directory, which the
/// resident app does not share. File URLs stay as they are.
QString absolutePath(const QString &path) {
  return path.isEmpty() || QUrl(path).isLocalFile() ? path : QFileInfo(path).absoluteFilePath();
}

/// For the command line's side: its paths become absolute on the way out.
QJsonObject encodeRequest(const CaptureRequest &request) {
  QJsonObject json{
      {u"filePath"_s, absolutePath(request.filePath)},
      {u"clipboard"_s, request.clipboardInput},
      {u"editorWindow"_s, request.editorWindowMode},
      {u"quickOutput"_s, std::to_underlying(request.quickOutputMode)},
      {u"captureMode"_s, std::to_underlying(request.captureMode)},
      {u"recordPicker"_s, request.recordPicker},
      {u"handoffToken"_s, request.handoffToken},
      {u"handoffMonitor"_s, request.handoffMonitor},
  };
  if (request.pin)
    json.insert(u"pin"_s, QJsonObject{{u"path"_s, absolutePath(request.pin->path)},
                                      {u"lifetime"_s, std::to_underlying(request.pin->lifetime)}});
  if (request.pinDocument)
    json.insert(u"pinDocument"_s, absolutePath(*request.pinDocument));
  return json;
}

/// `value` as an `Enum` from its first value to `last`; none for anything else.
template <typename Enum>
std::optional<Enum> enumValue(const QJsonValue &value, Enum last) {
  const int raw = value.toInt(-1);
  if (raw < 0 || raw > std::to_underlying(last))
    return std::nullopt;
  return static_cast<Enum>(raw);
}

std::optional<CaptureRequest> decodeRequest(const QJsonObject &json) {
  const auto quickOutput = enumValue(json[u"quickOutput"_s], QuickOutputMode::CopyAndPreview);
  const auto captureMode = enumValue(json[u"captureMode"_s], CaptureEditor::CaptureMode::File);
  if (!quickOutput || !captureMode)
    return std::nullopt;
  CaptureRequest request;
  request.filePath = json[u"filePath"_s].toString();
  request.clipboardInput = json[u"clipboard"_s].toBool();
  request.editorWindowMode = json[u"editorWindow"_s].toBool();
  request.quickOutputMode = *quickOutput;
  request.captureMode = *captureMode;
  request.recordPicker = json[u"recordPicker"_s].toBool();
  request.handoffToken = json[u"handoffToken"_s].toString();
  request.handoffMonitor = json[u"handoffMonitor"_s].toString();
  if (json.contains(u"pin"_s)) {
    const QJsonObject pin = json[u"pin"_s].toObject();
    const auto lifetime = enumValue(pin[u"lifetime"_s], PinLifetime::Persistent);
    if (!lifetime)
      return std::nullopt;
    request.pin = CaptureRequest::Pin{pin[u"path"_s].toString(), *lifetime};
  }
  if (json.contains(u"pinDocument"_s))
    request.pinDocument = json[u"pinDocument"_s].toString();
  return request;
}

constexpr int kConnectMs = 1000;
/// How long a command line waits for the app to act on its request: a
/// capture, or decoding a large image, takes a moment.
constexpr int kAnswerMs = 30000;
/// How long a command line waits for an OmaCap that is starting to listen.
constexpr int kStartMs = 15000;
/// Longer than any request; a client sending more is dropped.
constexpr qint64 kMaxMessageBytes = 64 * 1024;

/// Hands `request` to the resident OmaCap listening at `socketPath`, or only
/// asks whether one listens when there is none. Its exit code; none when
/// nothing listens there.
std::optional<int> forward(const QString &socketPath,
                           const std::optional<CaptureRequest> &request) {
  QLocalSocket socket;
  socket.connectToServer(socketPath);
  if (!socket.waitForConnected(kConnectMs))
    return std::nullopt;
  QJsonObject message{{u"version"_s, QString::fromLatin1(OMACAP_VERSION)}};
  if (request)
    message.insert(u"request"_s, encodeRequest(*request));
  socket.write(QJsonDocument(message).toJson(QJsonDocument::Compact) + '\n');
  while (!socket.canReadLine()) {
    // The app may have acted on it, so this does not retry.
    if (!socket.waitForReadyRead(kAnswerMs)) {
      qCritical("OmaCap took the request but did not answer");
      return 1;
    }
  }
  const QJsonObject reply = QJsonDocument::fromJson(socket.readLine()).object();
  if (const QString error = reply[u"error"_s].toString(); !error.isEmpty())
    qCritical().noquote() << error;
  return reply[u"exitCode"_s].toInt(1);
}

/// forward(), once an OmaCap that is starting up listens.
std::optional<int> forwardOnceListening(const QString &socketPath,
                                        const std::optional<CaptureRequest> &request) {
  const QDeadlineTimer deadline(kStartMs);
  do {
    if (const auto answered = forward(socketPath, request))
      return answered;
    QThread::msleep(50);
  } while (!deadline.hasExpired());
  return std::nullopt;
}

/// Starts this bundle as the resident app through LaunchServices, which
/// makes OmaCap.app, not the terminal that ran this, responsible for its
/// Screen Recording permission. False when this binary is not in an app
/// bundle or LaunchServices refused.
bool launchResidentApp() {
  NSURL *bundle = NSBundle.mainBundle.bundleURL;
  if (![bundle.pathExtension isEqualToString:@"app"])
    return false;
  NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
  configuration.arguments = @[ @"--agent" ];
  configuration.activates = NO;
  configuration.addsToRecentItems = NO;
  // This process is an instance of the app too: LaunchServices would only
  // bring it forward.
  configuration.createsNewApplicationInstance = YES;
  // The app finds the agent socket, its state and the test hooks where this
  // process does.
  NSDictionary<NSString *, NSString *> *inherited = NSProcessInfo.processInfo.environment;
  NSMutableDictionary<NSString *, NSString *> *environment = [NSMutableDictionary dictionary];
  for (NSString *name in inherited)
    if ([name hasPrefix:@"OMACAP_"])
      environment[name] = inherited[name];
  configuration.environment = environment;
  // The handler runs on another queue, and may outlive the wait.
  const auto launched = std::make_shared<std::atomic<bool>>(false);
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  [NSWorkspace.sharedWorkspace
      openApplicationAtURL:bundle
             configuration:configuration
         completionHandler:^(NSRunningApplication *application, NSError *error) {
           if (error)
             qWarning().noquote() << QString::fromNSString(error.localizedDescription);
           launched->store(application != nil);
           dispatch_semaphore_signal(done);
         }];
  dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, int64_t(10 * NSEC_PER_SEC)));
  return launched->load();
}

/// Takes the lock only the resident app holds, clearing one left by an
/// OmaCap that has exited. NoError once held; LockFailedError while a live
/// OmaCap holds it.
QLockFile::LockError takeAgentLock(QLockFile &lock) {
  // Never stale by age: the resident app runs for days.
  lock.setStaleLockTime(0);
  if (lock.tryLock(0))
    return QLockFile::NoError;
  qint64 pid = 0;
  if (lock.error() == QLockFile::LockFailedError && lock.getLockInfo(&pid, nullptr, nullptr) &&
      pid > 0 && ::kill(static_cast<pid_t>(pid), 0) != 0 && errno == ESRCH) {
    lock.removeStaleLockFile();
    if (lock.tryLock(0))
      return QLockFile::NoError;
  }
  return lock.error();
}

// The capture hotkey, in the user's config. Absent means the default; empty
// means the user turned it off.
constexpr auto kHotkeySetting = u"capture/hotkey";

/// ⌥⇧4, beside macOS's own ⌘⇧4.
QKeySequence defaultHotkey() {
  return QKeySequence(Qt::AltModifier | Qt::ShiftModifier | Qt::Key_4);
}

QKeySequence savedHotkey() {
  const QSettings settings(defaultConfigPath(), QSettings::IniFormat);
  if (!settings.contains(kHotkeySetting))
    return defaultHotkey();
  return QKeySequence::fromString(settings.value(kHotkeySetting).toString(),
                                  QKeySequence::PortableText);
}

void saveHotkey(const QKeySequence &hotkey) {
  const QString path = defaultConfigPath();
  QDir().mkpath(QFileInfo(path).absolutePath());
  QSettings settings(path, QSettings::IniFormat);
  settings.setValue(kHotkeySetting, hotkey.toString(QKeySequence::PortableText));
}

struct KeyCode {
  Qt::Key key;
  UInt32 code;
};
/// Function keys: a hotkey on one alone takes nothing from typing.
constexpr std::array kFunctionKeys{
    KeyCode{Qt::Key_F1, kVK_F1},   KeyCode{Qt::Key_F2, kVK_F2},   KeyCode{Qt::Key_F3, kVK_F3},
    KeyCode{Qt::Key_F4, kVK_F4},   KeyCode{Qt::Key_F5, kVK_F5},   KeyCode{Qt::Key_F6, kVK_F6},
    KeyCode{Qt::Key_F7, kVK_F7},   KeyCode{Qt::Key_F8, kVK_F8},   KeyCode{Qt::Key_F9, kVK_F9},
    KeyCode{Qt::Key_F10, kVK_F10}, KeyCode{Qt::Key_F11, kVK_F11}, KeyCode{Qt::Key_F12, kVK_F12},
    KeyCode{Qt::Key_F13, kVK_F13}, KeyCode{Qt::Key_F14, kVK_F14}, KeyCode{Qt::Key_F15, kVK_F15},
    KeyCode{Qt::Key_F16, kVK_F16}, KeyCode{Qt::Key_F17, kVK_F17}, KeyCode{Qt::Key_F18, kVK_F18},
    KeyCode{Qt::Key_F19, kVK_F19}, KeyCode{Qt::Key_F20, kVK_F20},
};
/// Where every other key sits on an ANSI keyboard: Carbon registers key
/// positions, not characters. A recorded ⇧ chord may name the shifted
/// character ($ for ⇧4), so those map to their key too.
constexpr std::array kKeyCodes{
    KeyCode{Qt::Key_A, kVK_ANSI_A}, KeyCode{Qt::Key_B, kVK_ANSI_B}, KeyCode{Qt::Key_C, kVK_ANSI_C},
    KeyCode{Qt::Key_D, kVK_ANSI_D}, KeyCode{Qt::Key_E, kVK_ANSI_E}, KeyCode{Qt::Key_F, kVK_ANSI_F},
    KeyCode{Qt::Key_G, kVK_ANSI_G}, KeyCode{Qt::Key_H, kVK_ANSI_H}, KeyCode{Qt::Key_I, kVK_ANSI_I},
    KeyCode{Qt::Key_J, kVK_ANSI_J}, KeyCode{Qt::Key_K, kVK_ANSI_K}, KeyCode{Qt::Key_L, kVK_ANSI_L},
    KeyCode{Qt::Key_M, kVK_ANSI_M}, KeyCode{Qt::Key_N, kVK_ANSI_N}, KeyCode{Qt::Key_O, kVK_ANSI_O},
    KeyCode{Qt::Key_P, kVK_ANSI_P}, KeyCode{Qt::Key_Q, kVK_ANSI_Q}, KeyCode{Qt::Key_R, kVK_ANSI_R},
    KeyCode{Qt::Key_S, kVK_ANSI_S}, KeyCode{Qt::Key_T, kVK_ANSI_T}, KeyCode{Qt::Key_U, kVK_ANSI_U},
    KeyCode{Qt::Key_V, kVK_ANSI_V}, KeyCode{Qt::Key_W, kVK_ANSI_W}, KeyCode{Qt::Key_X, kVK_ANSI_X},
    KeyCode{Qt::Key_Y, kVK_ANSI_Y}, KeyCode{Qt::Key_Z, kVK_ANSI_Z}, KeyCode{Qt::Key_0, kVK_ANSI_0},
    KeyCode{Qt::Key_1, kVK_ANSI_1}, KeyCode{Qt::Key_2, kVK_ANSI_2}, KeyCode{Qt::Key_3, kVK_ANSI_3},
    KeyCode{Qt::Key_4, kVK_ANSI_4}, KeyCode{Qt::Key_5, kVK_ANSI_5}, KeyCode{Qt::Key_6, kVK_ANSI_6},
    KeyCode{Qt::Key_7, kVK_ANSI_7}, KeyCode{Qt::Key_8, kVK_ANSI_8}, KeyCode{Qt::Key_9, kVK_ANSI_9},
    KeyCode{Qt::Key_ParenRight, kVK_ANSI_0}, KeyCode{Qt::Key_Exclam, kVK_ANSI_1},
    KeyCode{Qt::Key_At, kVK_ANSI_2}, KeyCode{Qt::Key_NumberSign, kVK_ANSI_3},
    KeyCode{Qt::Key_Dollar, kVK_ANSI_4}, KeyCode{Qt::Key_Percent, kVK_ANSI_5},
    KeyCode{Qt::Key_AsciiCircum, kVK_ANSI_6}, KeyCode{Qt::Key_Ampersand, kVK_ANSI_7},
    KeyCode{Qt::Key_Asterisk, kVK_ANSI_8}, KeyCode{Qt::Key_ParenLeft, kVK_ANSI_9},
    KeyCode{Qt::Key_Minus, kVK_ANSI_Minus}, KeyCode{Qt::Key_Underscore, kVK_ANSI_Minus},
    KeyCode{Qt::Key_Equal, kVK_ANSI_Equal}, KeyCode{Qt::Key_Plus, kVK_ANSI_Equal},
    KeyCode{Qt::Key_BracketLeft, kVK_ANSI_LeftBracket},
    KeyCode{Qt::Key_BraceLeft, kVK_ANSI_LeftBracket},
    KeyCode{Qt::Key_BracketRight, kVK_ANSI_RightBracket},
    KeyCode{Qt::Key_BraceRight, kVK_ANSI_RightBracket},
    KeyCode{Qt::Key_Backslash, kVK_ANSI_Backslash}, KeyCode{Qt::Key_Bar, kVK_ANSI_Backslash},
    KeyCode{Qt::Key_Semicolon, kVK_ANSI_Semicolon}, KeyCode{Qt::Key_Colon, kVK_ANSI_Semicolon},
    KeyCode{Qt::Key_Apostrophe, kVK_ANSI_Quote}, KeyCode{Qt::Key_QuoteDbl, kVK_ANSI_Quote},
    KeyCode{Qt::Key_Comma, kVK_ANSI_Comma}, KeyCode{Qt::Key_Less, kVK_ANSI_Comma},
    KeyCode{Qt::Key_Period, kVK_ANSI_Period}, KeyCode{Qt::Key_Greater, kVK_ANSI_Period},
    KeyCode{Qt::Key_Slash, kVK_ANSI_Slash}, KeyCode{Qt::Key_Question, kVK_ANSI_Slash},
    KeyCode{Qt::Key_QuoteLeft, kVK_ANSI_Grave}, KeyCode{Qt::Key_AsciiTilde, kVK_ANSI_Grave},
    KeyCode{Qt::Key_Space, kVK_Space}, KeyCode{Qt::Key_Return, kVK_Return},
    KeyCode{Qt::Key_Tab, kVK_Tab}, KeyCode{Qt::Key_Backspace, kVK_Delete},
    KeyCode{Qt::Key_Delete, kVK_ForwardDelete}, KeyCode{Qt::Key_Left, kVK_LeftArrow},
    KeyCode{Qt::Key_Right, kVK_RightArrow}, KeyCode{Qt::Key_Up, kVK_UpArrow},
    KeyCode{Qt::Key_Down, kVK_DownArrow}, KeyCode{Qt::Key_Home, kVK_Home},
    KeyCode{Qt::Key_End, kVK_End}, KeyCode{Qt::Key_PageUp, kVK_PageUp},
    KeyCode{Qt::Key_PageDown, kVK_PageDown},
};

/// A hotkey as Carbon registers it.
struct CarbonHotkey {
  UInt32 code;
  UInt32 modifiers;
};

/// `hotkey` for Carbon; none for several chords, a key with no position, or
/// one that would take ordinary typing (no modifier but ⇧, off the function
/// keys).
std::optional<CarbonHotkey> carbonHotkey(const QKeySequence &hotkey) {
  if (hotkey.count() != 1)
    return std::nullopt;
  const QKeyCombination chord = hotkey[0];
  const Qt::KeyboardModifiers modifiers = chord.keyboardModifiers();
  // Qt calls ⌘ Control and ⌃ Meta on macOS.
  UInt32 carbon = 0;
  if (modifiers & Qt::ControlModifier)
    carbon |= cmdKey;
  if (modifiers & Qt::MetaModifier)
    carbon |= controlKey;
  if (modifiers & Qt::AltModifier)
    carbon |= optionKey;
  if (modifiers & Qt::ShiftModifier)
    carbon |= shiftKey;
  const auto find = [key = chord.key()](const auto &table) {
    const auto found = std::ranges::find(table, key, &KeyCode::key);
    return found != table.end() ? std::optional(found->code) : std::nullopt;
  };
  if (const auto function = find(kFunctionKeys))
    return CarbonHotkey{*function, carbon};
  const auto code = find(kKeyCodes);
  if (!code || (carbon & ~UInt32(shiftKey)) == 0)
    return std::nullopt;
  return CarbonHotkey{*code, carbon};
}

/// The capture shortcut, registered with Carbon so that it works in
/// whichever app is in front. GUI thread.
class GlobalHotkey {
public:
  /// `pressed` runs inside Carbon's event dispatch, on the GUI thread.
  explicit GlobalHotkey(std::function<void()> pressed) : pressed_(std::move(pressed)) {
    const EventTypeSpec spec{kEventClassKeyboard, kEventHotKeyPressed};
    if (InstallApplicationEventHandler(&GlobalHotkey::onEvent, 1, &spec, this, &handler_) != noErr) {
      handler_ = nullptr;
      qWarning("Could not listen for the capture shortcut");
    }
  }
  ~GlobalHotkey() {
    if (registered_)
      UnregisterEventHotKey(registered_);
    if (handler_)
      RemoveEventHandler(handler_);
  }
  GlobalHotkey(const GlobalHotkey &) = delete;
  GlobalHotkey &operator=(const GlobalHotkey &) = delete;

  /// Registers `hotkey` instead of the current one, or nothing for an empty
  /// one. False, keeping the current one, when Carbon cannot have it: a
  /// chord it has no key for, or one another app holds.
  bool set(const QKeySequence &hotkey) {
    if (hotkey == current_)
      return true;
    EventHotKeyRef replacement = nullptr;
    const UInt32 id = ++serial_;
    if (!hotkey.isEmpty()) {
      const auto carbon = carbonHotkey(hotkey);
      // Registered beside the current one first, so a refusal leaves it.
      if (!carbon || !handler_ ||
          RegisterEventHotKey(carbon->code, carbon->modifiers, EventHotKeyID{kSignature, id},
                              GetApplicationEventTarget(), 0, &replacement) != noErr)
        return false;
    }
    if (registered_)
      UnregisterEventHotKey(registered_);
    registered_ = replacement;
    registeredId_ = replacement ? id : 0;
    current_ = hotkey;
    return true;
  }

  /// What is registered; empty for nothing.
  [[nodiscard]] QKeySequence current() const { return current_; }

private:
  static OSStatus onEvent(EventHandlerCallRef, EventRef event, void *context) {
    auto *self = static_cast<GlobalHotkey *>(context);
    EventHotKeyID id{};
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, nullptr, sizeof(id),
                          nullptr, &id) != noErr ||
        id.signature != kSignature || id.id != self->registeredId_ || self->registeredId_ == 0)
      return eventNotHandledErr;
    self->pressed_();
    return noErr;
  }

  /// 'OmCp', spelled out: a multi-character literal is a warning.
  static constexpr OSType kSignature = (OSType('O') << 24) | (OSType('m') << 16) |
                                       (OSType('C') << 8) | OSType('p');
  std::function<void()> pressed_;
  EventHandlerRef handler_ = nullptr;
  EventHotKeyRef registered_ = nullptr;
  UInt32 registeredId_ = 0;
  UInt32 serial_ = 0;
  QKeySequence current_;
};

/// The resident app. Everything that asks for a capture, an editor or a pin
/// ends up in route(), which keeps to one capture or editor session at a
/// time as Linux's instance lock does. GUI thread.
class AppHost final : public QObject {
public:
  explicit AppHost(QString socketPath) : socketPath_(std::move(socketPath)) {}
  ~AppHost() override;
  AppHost(const AppHost &) = delete;
  AppHost &operator=(const AppHost &) = delete;

  /// Listens on the agent socket, then sets the app up: the theme, the menu
  /// bar item, the hotkey. False when the socket cannot be listened on.
  /// Holding the agent lock, so nothing else listens there.
  bool start();
  /// Acts on `request`, returning once it is under way. A pin opens beside
  /// whatever is up. A capture closes an open session instead of starting,
  /// which is how the hotkey toggles the picker; an image replaces it.
  Outcome route(const CaptureRequest &request);

protected:
  bool eventFilter(QObject *watched, QEvent *event) override;

private:
  struct Session {
    QPointer<CaptureEditor> editor;
    /// Outlives the editor (overlay-surface.hpp); null for a windowed one.
    std::unique_ptr<OverlaySurface> overlay;
    bool windowed = false;
  };

  Outcome routeArguments(const QStringList &arguments);
  Outcome startSession(const CaptureRequest &request);
  Outcome startCapture(const CaptureRequest &request);
  Outcome startEditor(const CaptureRequest &request);
  Outcome present(CaptureEditor *editor, QScreen *screen, bool windowed);
  void finishSession();
  Outcome openPin(const CaptureRequest::Pin &pin);
  void installLauncher();
  void quitOnSignals();
  void watchDisplays();
  void serve(QLocalSocket *client);
  QJsonObject answer(const QByteArray &line);
  bool changeHotkey(const QKeySequence &hotkey);
  void quit();

  QString socketPath_;
  QLocalServer server_;
  Session session_;
  /// The image to edit once the session it replaces has gone.
  std::optional<CaptureRequest> next_;
  QList<QPointer<QWidget>> pins_;
  bool quitting_ = false;
  /// SIGINT and SIGTERM, handled on their own serial queue.
  dispatch_queue_t signalQueue_ = nil;
  std::vector<dispatch_source_t> signalSources_;
  // Leaves Carbon's dispatch before capturing: the picker may run a while.
  GlobalHotkey hotkey_{[this] {
    static_cast<void>(QMetaObject::invokeMethod(
        this, [this] { static_cast<void>(routeArguments({})); }, Qt::QueuedConnection));
  }};
};

AppHost::~AppHost() {
  // Nothing may launch into a host that is going, or post to it.
  setOmacapLauncher({});
  for (const dispatch_source_t &source : signalSources_)
    dispatch_source_cancel(source);
  if (signalQueue_)
    dispatch_sync(signalQueue_, ^{});
  for (const int number : {SIGINT, SIGTERM})
    ::signal(number, SIG_DFL);
  quitting_ = true;
  next_.reset();
  // While the application is still up: editors and pins drain their workers
  // as they go, and the overlay hands the keyboard back.
  delete session_.editor.data();
  for (const QPointer<QWidget> &pin : std::as_const(pins_))
    delete pin.data();
}

bool AppHost::start() {
  // The agent lock is held: a socket file left here belongs to no one.
  QLocalServer::removeServer(socketPath_);
  server_.setSocketOptions(QLocalServer::UserAccessOption);
  if (!server_.listen(socketPath_)) {
    qCritical().noquote() << u"Could not listen on %1: %2"_s.arg(socketPath_, server_.errorString());
    return false;
  }
  connect(&server_, &QLocalServer::newConnection, this, [this] {
    while (QLocalSocket *client = server_.nextPendingConnection())
      serve(client);
  });

  QApplication::setQuitOnLastWindowClosed(false);
  startMacThemeBridge();
  setInDock(false);
  installLauncher();
  quitOnSignals();
  // Handoffs and pins an OmaCap that did not quit cleanly left behind. Both
  // keep anything younger than a day, and pins anything still locked.
  static_cast<void>(QtConcurrent::run([] {
    pruneEditorHandoffs();
    prunePinnedSnapshots();
  }));
  watchDisplays();

  const QKeySequence hotkey = savedHotkey();
  if (!hotkey_.set(hotkey)) {
    const QString shown = hotkey.toString(QKeySequence::NativeText);
    qWarning().noquote() << u"Could not register the capture shortcut %1"_s.arg(shown);
    sendCaptureNotification(u"OmaCap could not take %1, which another app may hold. Choose "
                            u"another shortcut from OmaCap's menu."_s.arg(shown));
  }
  installMenuBar(
      MenuBarActions{
          .onCapture = [this] { static_cast<void>(routeArguments({})); },
          .onEditClipboard = [this] { static_cast<void>(routeArguments({u"--clipboard"_s})); },
          .onOpenFile =
              [this](const QString &path) {
                static_cast<void>(routeArguments({u"--file"_s, path}));
              },
          .onOpenOnboarding = [] { showOnboardingWindow([] { prewarmScreenCapture(); }); },
          .onHotkeyChanged = [this](const QKeySequence &chosen) { return changeHotkey(chosen); },
          .onQuit = [this] { quit(); },
      },
      hotkey_.current());
  // Finder's open requests reach the application object.
  qApp->installEventFilter(this);
  return true;
}

bool AppHost::eventFilter(QObject *watched, QEvent *event) {
  // Open With in Finder, an image dropped on the app, `open -a OmaCap a.png`.
  if (event->type() == QEvent::FileOpen && watched == qApp) {
    const auto *open = static_cast<QFileOpenEvent *>(event);
    const QString path = open->file().isEmpty() ? open->url().toLocalFile() : open->file();
    static_cast<void>(routeArguments({u"--file"_s, path}));
    return true;
  }
  return QObject::eventFilter(watched, event);
}

void AppHost::installLauncher() {
  // What shared code launches (a saved preview, a pin, the editor from a
  // pin, W between the editors) comes back here. The arguments resolve on
  // the launching thread, often a worker; the request runs on this one.
  setOmacapLauncher([host = QPointer<AppHost>(this)](const QStringList &arguments) {
    auto request = requestFor(arguments);
    if (!request) {
      qWarning().noquote() << request.error().message;
      return false;
    }
    QObject *application = QCoreApplication::instance();
    return application &&
           QMetaObject::invokeMethod(
               application,
               [host, request = *std::move(request)] {
                 if (host)
                   static_cast<void>(host->route(request));
               },
               Qt::QueuedConnection);
  });
}

void AppHost::quitOnSignals() {
  // Ctrl+C on `OmaCap --agent`, or a kill, quits as the menu does, so the
  // socket goes with the app. A serial queue, so the destructor can wait out
  // a handler in flight.
  signalQueue_ = dispatch_queue_create("dev.omacap.signals", DISPATCH_QUEUE_SERIAL);
  AppHost *host = this;
  for (const int number : {SIGINT, SIGTERM}) {
    // Delivered to the source instead.
    ::signal(number, SIG_IGN);
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL,
                                                      uintptr_t(number), 0, signalQueue_);
    dispatch_source_set_event_handler(source, ^{
      static_cast<void>(
          QMetaObject::invokeMethod(host, [host] { host->quit(); }, Qt::QueuedConnection));
    });
    dispatch_resume(source);
    signalSources_.push_back(source);
  }
}

void AppHost::watchDisplays() {
  // The capture path is warmed for the displays as they are now
  // (screen-permission.hpp).
  prewarmScreenCapture();
  const auto prewarm = [] { prewarmScreenCapture(); };
  const auto watch = [this, prewarm](QScreen *screen) {
    connect(screen, &QScreen::geometryChanged, this, prewarm);
  };
  for (QScreen *screen : QGuiApplication::screens())
    watch(screen);
  connect(qApp, &QGuiApplication::screenAdded, this, [watch, prewarm](QScreen *screen) {
    watch(screen);
    prewarm();
  });
  connect(qApp, &QGuiApplication::screenRemoved, this, prewarm);
  connect(qApp, &QGuiApplication::primaryScreenChanged, this, prewarm);
}

void AppHost::serve(QLocalSocket *client) {
  connect(client, &QLocalSocket::disconnected, client, &QObject::deleteLater);
  connect(client, &QLocalSocket::readyRead, this, [this, client] {
    if (!client->canReadLine()) {
      if (client->bytesAvailable() > kMaxMessageBytes)
        client->abort();
      return;
    }
    const QJsonObject reply = answer(client->readLine());
    client->write(QJsonDocument(reply).toJson(QJsonDocument::Compact) + '\n');
    // Writes what is pending first.
    client->disconnectFromServer();
  });
}

QJsonObject AppHost::answer(const QByteArray &line) {
  const auto reply = [](int exitCode, const QString &error = {}) {
    QJsonObject json{{u"exitCode"_s, exitCode}};
    if (!error.isEmpty())
      json.insert(u"error"_s, error);
    return json;
  };
  const QJsonObject message = QJsonDocument::fromJson(line).object();
  // After an update, the command line may be newer than the app still
  // running: their requests need not agree.
  const QString version = message[u"version"_s].toString();
  if (version != QLatin1StringView(OMACAP_VERSION))
    return reply(1, u"OmaCap %1 is running; quit it from the menu bar to use OmaCap %2"_s.arg(
                        QLatin1StringView(OMACAP_VERSION), version));
  if (!message.contains(u"request"_s))
    return reply(0);
  const auto request = decodeRequest(message[u"request"_s].toObject());
  if (!request)
    return reply(2, u"OmaCap could not read the request"_s);
  const Outcome routed = route(*request);
  return routed ? reply(0) : reply(routed.error().exitCode, routed.error().message);
}

Outcome AppHost::routeArguments(const QStringList &arguments) {
  auto request = requestFor(arguments);
  if (!request)
    return fail(request.error().message, request.error().exitCode);
  return route(*request);
}

Outcome AppHost::route(const CaptureRequest &request) {
  if (quitting_)
    return std::unexpected(CaptureRequestError{u"OmaCap is quitting"_s, 1});
  if (request.pin)
    return openPin(*request.pin);
  if (session_.editor) {
    next_ = request.editingImage() ? std::optional(request) : std::nullopt;
    // Deleted once closed (present()); its going starts next_.
    session_.editor->close();
    return {};
  }
  return startSession(request);
}

Outcome AppHost::startSession(const CaptureRequest &request) {
  if (request.editingImage())
    return startEditor(request);
  // Without it macOS hands over the wallpaper instead of the screen. The
  // test capture source needs none.
  if (!hasScreenCapturePermission() && qEnvironmentVariableIsEmpty("OMACAP_TEST_CAPTURE")) {
    showOnboardingWindow([] { prewarmScreenCapture(); });
    return std::unexpected(CaptureRequestError{
        u"OmaCap needs the Screen Recording permission: allow it in the window that opened"_s, 1});
  }
  return startCapture(request);
}

Outcome AppHost::startCapture(const CaptureRequest &request) {
  CaptureData capture;
  QString error;
  // A full-screen copy or save needs no picker, so no window list either.
  const bool instantOutput = request.captureMode == CaptureEditor::CaptureMode::Fullscreen &&
                             request.quickOutputMode != QuickOutputMode::None &&
                             request.quickOutputMode != QuickOutputMode::CopyAndPreview;
  if (!probeFocusedMonitor(capture.monitor, error) ||
      !captureMonitorPixels(capture.monitor, capture, !instantOutput, error))
    return fail(u"Screenshot failed: %1"_s.arg(error));

  if (instantOutput) {
    const QSize native(qRound(capture.previewSize.width() * capture.monitor.scale),
                       qRound(capture.previewSize.height() * capture.monitor.scale));
    const QImage output = capture.monitor.scale <= 1.0 || capture.source.size() == native
                              ? capture.source
                              : renderCapture(capture, QRectF(QPointF(), capture.previewSize), {},
                                              CaptureLook::plain());
    if (!quickOutput(output, request.quickOutputMode, error, capture.previewSize))
      return fail(error);
    return {};
  }
  qInfo().noquote() << u"Captured %1 with %2 selectable windows"_s.arg(capture.monitor.name)
                           .arg(capture.windows.size());
  QScreen *screen = screenNamed(capture.monitor.name);
  auto *editor = new CaptureEditor(std::move(capture), request.captureMode,
                                   request.quickOutputMode, {}, nullptr, request.editorWindowMode);
  return present(editor, screen, false);
}

Outcome AppHost::startEditor(const CaptureRequest &request) {
  std::shared_ptr<PinSnapshotFile> pinDocument;
  if (request.pinDocument) {
    if (!PinSnapshotFile::isOwnedPath(*request.pinDocument))
      return fail(u"Invalid pinned document"_s);
    pinDocument = std::make_shared<PinSnapshotFile>(*request.pinDocument);
    if (!pinDocument->isLocked())
      return fail(u"Could not retain the pinned document"_s);
  }
  QImage image;
  OperationLog restoredLog;
  QString error;
  QString filePath;
  if (request.clipboardInput) {
    if (!loadClipboardImage(image, error))
      return fail(u"Could not load clipboard image: %1"_s.arg(error));
  } else {
    filePath = QUrl(request.filePath).toLocalFile();
    if (filePath.isEmpty())
      filePath = request.filePath;
    if (!image.load(filePath))
      return fail(u"Could not load image: %1"_s.arg(filePath));
    const QString sidecar = operationLogPath(filePath);
    if (QFile::exists(sidecar) && !loadOperationLog(sidecar, restoredLog, error))
      return fail(u"Could not restore operation log: %1"_s.arg(error));
    // Private handoff files are ours once source and log are in memory.
    removeEditorHandoff(filePath, request.handoffToken);
  }
  qInfo().noquote() << u"Opened %1 for annotation (%2x%3)"_s
                           .arg(filePath.isEmpty() ? u"clipboard image"_s : filePath)
                           .arg(image.width())
                           .arg(image.height());
  CaptureData capture;
  describeFileCapture(capture, image, restoredLog);
  capture.monitor.name = request.handoffMonitor;
  const QSize preview = capture.previewSize;
  QScreen *screen = screenNamed(capture.monitor.name);

  auto *editor = new CaptureEditor(std::move(capture), CaptureEditor::CaptureMode::File,
                                   request.quickOutputMode, restoredLog);
  editor->setPinDocument(std::move(pinDocument));
  // --editor, or the config's [editor] mode, as on Linux: W hands an image
  // between the two.
  if (!request.editorWindowMode)
    return present(editor, screen, false);

  editor->setWindowedPresentation(true);
  editor->setWindowedBackdropOpaque(loadEditorWindowBackdropOpaque(defaultConfigPath()));
  editor->setWindowTitle(filePath.isEmpty()
                             ? u"OmaCap"_s
                             : u"OmaCap %1"_s.arg(QFileInfo(filePath).fileName()));
  // Hug what is being annotated: a handed-off capture keeps its whole
  // monitor underneath its selection.
  const QSizeF selection = editor->currentSelection().size();
  const QSize hugged = selection.isEmpty() ? preview : selection.toSize();
  const int legendHeight =
      hotkeyLegendAnchoredSize(editorHotkeyEntries(), std::max(392, hugged.width() + 100))
          .height();
  const QRect available = screen->availableGeometry();
  editor->setMinimumSize(640, 420);
  editor->resize(editorWindowSize(hugged, available.size(), legendHeight));
  editor->setScreen(screen);
  editor->move(available.center() - editor->rect().center());
  return present(editor, screen, true);
}

Outcome AppHost::present(CaptureEditor *editor, QScreen *screen, bool windowed) {
  // Closing deletes it, and its going ends the session (finishSession).
  editor->setAttribute(Qt::WA_DeleteOnClose);
  if (!windowed) {
    editor->setScreen(screen);
    editor->setGeometry(screen->geometry());
    session_.overlay = OverlaySurface::attach(*editor, screen);
    if (!session_.overlay) {
      delete editor;
      return fail(u"Could not create the capture overlay"_s);
    }
    editor->setOverlaySurface(session_.overlay.get());
  }
  session_.editor = editor;
  session_.windowed = windowed;
  connect(editor, &QObject::destroyed, this, [this] { finishSession(); });
  if (windowed)
    setInDock(true);
  editor->show();
  if (windowed) {
    // A menu bar app is not in front: bring the window to the user.
    activateApp();
    editor->raise();
    editor->activateWindow();
  }
  editor->setFocus(Qt::ActiveWindowFocusReason);
  return {};
}

void AppHost::finishSession() {
  // Goes at the end, after the next session is up: the overlay gives the
  // keyboard back to the app it took it from only when nothing of OmaCap's
  // took it over.
  const std::unique_ptr<OverlaySurface> overlay = std::move(session_.overlay);
  session_ = {};
  if (quitting_)
    return;
  setInDock(false);
  if (auto next = std::exchange(next_, std::nullopt))
    static_cast<void>(startSession(*next));
}

Outcome AppHost::openPin(const CaptureRequest::Pin &pin) {
  pins_.removeIf([](const QPointer<QWidget> &open) { return open.isNull(); });
  // Only that pin goes when the desktop refuses it, where Linux ends its
  // pin's process.
  QWidget *window = openPinnedCapture(pin.path, pin.lifetime, [](QWidget &refused) {
    refused.close();
    refused.deleteLater();
  });
  if (!window)
    return fail(u"Could not open the pinned image %1"_s.arg(pin.path));
  window->setAttribute(Qt::WA_DeleteOnClose);
  pins_.append(window);
  return {};
}

bool AppHost::changeHotkey(const QKeySequence &hotkey) {
  if (!hotkey_.set(hotkey))
    return false;
  saveHotkey(hotkey);
  return true;
}

void AppHost::quit() {
  quitting_ = true;
  next_.reset();
  // The host's destructor closes what is open once the event loop is done.
  QCoreApplication::quit();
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

int runApp(const AppLaunch &launch) {
  const QString runtime = omacapRuntimeDir();
  if (runtime.isEmpty()) {
    qCritical("Could not create OmaCap's private runtime directory");
    return 1;
  }
  const QString socketPath = QDir(runtime).filePath(u"agent.sock"_s);
  if (const auto answered = forward(socketPath, launch.request)) {
    if (!launch.request)
      qInfo("OmaCap is already running");
    return *answered;
  }
  if (!launch.resident) {
    if (launchResidentApp()) {
      if (const auto answered = forwardOnceListening(socketPath, launch.request))
        return *answered;
      qCritical("OmaCap.app started but did not answer");
      return 1;
    }
    // Screen Recording is then asked for on the terminal's behalf.
    qWarning("Could not start OmaCap.app through LaunchServices; running it in this process");
  }

  QLockFile lock(QDir(runtime).filePath(u"agent.lock"_s));
  if (const QLockFile::LockError locked = takeAgentLock(lock); locked != QLockFile::NoError) {
    if (locked == QLockFile::LockFailedError) {
      // Another OmaCap is becoming the resident app: it takes the request
      // once it listens.
      if (const auto answered = forwardOnceListening(socketPath, launch.request))
        return *answered;
    }
    qCritical("Could not become the resident OmaCap: %s is held or unusable",
              qUtf8Printable(lock.fileName()));
    return 1;
  }
  AppHost host(socketPath);
  if (!host.start())
    return 1;
  if (launch.request)
    static_cast<void>(host.route(*launch.request));
  return QApplication::exec();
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

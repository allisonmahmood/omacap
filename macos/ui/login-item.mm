#import "login-item.h"

#import <ServiceManagement/ServiceManagement.h>

namespace {
// Remember the invitation, never a desired state to restore on startup.
NSString *const offeredKey = @"TurinOfferedOpenAtLogin";
}

@implementation TurinLoginItem

+ (instancetype)installedItem {
  // Never register a temporary copy from a disk image, build or App Translocation.
  NSString *path = NSBundle.mainBundle.bundleURL.URLByResolvingSymlinksInPath.path;
  NSString *userApps = [NSHomeDirectory() stringByAppendingString:@"/Applications/"];
  if (![path hasPrefix:@"/Applications/"] && ![path hasPrefix:userApps])
    return nil;
  TurinLoginItem *item = [[self alloc] initWithTitle:@"Open at Login"
                                             action:@selector(toggleLogin:)
                                      keyEquivalent:@""];
  item.target = item;
  [item refresh];
  // A zero-delay Qt timer can run before Finder delivers its document.
  // Wait for AppKit's launch notification, and skip CLI/--agent launches.
  if (NSProcessInfo.processInfo.arguments.count == 1)
    [NSNotificationCenter.defaultCenter addObserver:item
                                           selector:@selector(didFinishLaunching:)
                                               name:NSApplicationDidFinishLaunchingNotification
                                             object:NSApp];
  return item;
}

- (void)didFinishLaunching:(NSNotification *)notification {
  if (!NSApp.modalWindow)
    [self offerIfNeeded];
}

- (void)refresh {
  SMAppServiceStatus status = SMAppService.mainAppService.status;
  self.state = status == SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
  self.title = status == SMAppServiceStatusRequiresApproval ? @"Open at Login…" : @"Open at Login";
}

- (void)offerIfNeeded {
  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  if ([defaults boolForKey:offeredKey])
    return;
  // A first install can report either NotFound or NotRegistered. Leave
  // existing registrations alone, including ones disabled in Settings.
  SMAppServiceStatus status = SMAppService.mainAppService.status;
  if (status == SMAppServiceStatusEnabled || status == SMAppServiceStatusRequiresApproval) {
    [defaults setBool:YES forKey:offeredKey];
    return;
  }

  // Sparkle can relaunch while someone is typing. Show the standard panel
  // without activating Turin or entering a modal loop over the picker.
  _offer = [[NSAlert alloc] init];
  _offer.messageText = @"Open Turin at login?";
  _offer.informativeText = @"Your screenshot shortcut will be ready when you sign in.";
  NSButton *accept = [_offer addButtonWithTitle:@"Open at Login"];
  NSButton *decline = [_offer addButtonWithTitle:@"Not Now"];
  [_offer layout];
  accept.keyEquivalent = @"";
  decline.keyEquivalent = @"\033";
  for (NSButton *button in _offer.buttons) {
    button.target = self;
    button.action = @selector(answerOffer:);
  }
  _offer.window.hidesOnDeactivate = NO;
  [_offer.window center];
  [_offer.window orderFrontRegardless];
  if (_offer.window.visible)
    [defaults setBool:YES forKey:offeredKey];
  else
    [self dismissOffer];
}

- (void)dismissOffer {
  [NSNotificationCenter.defaultCenter removeObserver:self
                                                  name:NSApplicationDidFinishLaunchingNotification
                                                object:NSApp];
  [_offer.window orderOut:nil];
  _offer = nil;
}

- (void)answerOffer:(NSButton *)sender {
  const bool accepted = sender == _offer.buttons.firstObject;
  [self dismissOffer];
  if (accepted)
    [self setLoginEnabled:YES];
}

- (void)toggleLogin:(id)sender {
  [self dismissOffer];
  [NSUserDefaults.standardUserDefaults setBool:YES forKey:offeredKey];
  [self setLoginEnabled:self.state != NSControlStateValueOn];
}

- (void)setLoginEnabled:(BOOL)enable {
  SMAppService *service = SMAppService.mainAppService;
  SMAppServiceStatus status = service.status;
  NSError *error = nil;
  if (enable && status != SMAppServiceStatusEnabled && status != SMAppServiceStatusRequiresApproval)
    [service registerAndReturnError:&error];
  else if (!enable && status == SMAppServiceStatusEnabled)
    [service unregisterAndReturnError:&error];

  [self refresh];
  if (error)
    NSLog(@"Could not change Open at Login: %@", error);
  if (error || (enable && service.status == SMAppServiceStatusRequiresApproval))
    [SMAppService openSystemSettingsLoginItems];
}

@end

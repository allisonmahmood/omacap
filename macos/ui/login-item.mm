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
  NSString *userApps = [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/"];
  if (![path hasPrefix:@"/Applications/"] && ![path hasPrefix:userApps])
    return nil;
  TurinLoginItem *item = [[self alloc] initWithTitle:@"Open at Login"
                                             action:@selector(toggleLogin:)
                                      keyEquivalent:@""];
  item.target = item;
  [item refresh];
  return item;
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
  // A manually added login item, even one the user has since disabled, is a choice.
  [defaults setBool:YES forKey:offeredKey];
  if (SMAppService.mainAppService.status != SMAppServiceStatusNotRegistered)
    return;

  NSAlert *alert = [[NSAlert alloc] init];
  alert.messageText = @"Open Turin at login?";
  alert.informativeText = @"Your screenshot shortcut will be ready when you sign in.";
  [alert addButtonWithTitle:@"Open at Login"];
  [alert addButtonWithTitle:@"Not Now"].keyEquivalent = @"\033";
  [NSApp activate];
  if ([alert runModal] == NSAlertFirstButtonReturn)
    [self setLoginEnabled:YES];
}

- (void)toggleLogin:(id)sender {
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
  if (enable && service.status == SMAppServiceStatusRequiresApproval) {
    [SMAppService openSystemSettingsLoginItems];
  } else if (error) {
    NSAlert *alert = [NSAlert alertWithError:error];
    alert.messageText = @"Couldn’t change Open at Login";
    [NSApp activate];
    [alert runModal];
  }
}

@end

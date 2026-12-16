// Runs as a separate self-signed app on a disposable desktop. Drive AppKit
// directly so the test needs neither Accessibility nor Screen Recording.
#import "login-item.h"
#import <ServiceManagement/ServiceManagement.h>

#include <unistd.h>

namespace {
void checkState(TurinLoginItem *item, bool enabled) {
  const auto status = SMAppService.mainAppService.status;
  const auto expected = enabled ? SMAppServiceStatusEnabled : SMAppServiceStatusNotRegistered;
  if (status != expected || item.state != (enabled ? NSControlStateValueOn : NSControlStateValueOff)) {
    NSLog(@"Expected enabled=%d, got service=%ld menu=%ld", enabled, (long)status, (long)item.state);
    exit(1);
  }
}

void answer(TurinLoginItem *item, NSModalResponse response) {
  __block bool shown = false;
  [NSRunLoop.mainRunLoop performInModes:@[ NSModalPanelRunLoopMode ] block:^{
    shown = NSApp.modalWindow != nil;
    [NSApp stopModalWithCode:response];
  }];
  [item offerIfNeeded];
  if (!shown)
    exit(1);
}
} // namespace

int main(int argc, char **argv) {
  @autoreleasepool {
    alarm(30); // An unexpected second prompt must fail the test.
    [NSApplication sharedApplication];
    [NSApp finishLaunching];
    TurinLoginItem *item = [TurinLoginItem installedItem];
    if (!item || argc != 2)
      return 1;
    NSMenu *menu = [[NSMenu alloc] init];
    [menu addItem:item];
    if (strcmp(argv[1], "decline") == 0) {
      checkState(item, false);
      answer(item, NSAlertSecondButtonReturn);
      checkState(item, false);
    } else if (strcmp(argv[1], "accept") == 0) {
      checkState(item, false);
      answer(item, NSAlertFirstButtonReturn);
      checkState(item, true);
      [menu performActionForItemAtIndex:0];
      checkState(item, false);
    } else {
      [item offerIfNeeded];
      checkState(item, false);
      [menu performActionForItemAtIndex:0];
      checkState(item, true);
      // Disabling in System Settings should update the checkmark on menu open.
      if (![SMAppService.mainAppService unregisterAndReturnError:nil])
        return 1;
      [item refresh];
      checkState(item, false);
    }
  }
}

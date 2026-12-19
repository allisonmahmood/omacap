// Runs as a separate self-signed app on a disposable desktop. Drive AppKit
// directly so the test needs neither Accessibility nor Screen Recording.
#import "login-item.h"
#import <ServiceManagement/ServiceManagement.h>

#include <unistd.h>

namespace {
void checkState(TurinLoginItem *item, bool enabled) {
  const auto status = SMAppService.mainAppService.status;
  const bool matches = enabled ? status == SMAppServiceStatusEnabled
                               : status == SMAppServiceStatusNotRegistered ||
                                     status == SMAppServiceStatusNotFound;
  if (!matches || item.state != (enabled ? NSControlStateValueOn : NSControlStateValueOff)) {
    NSLog(@"Expected enabled=%d, got service=%ld menu=%ld", enabled, (long)status, (long)item.state);
    exit(1);
  }
}

void answer(TurinLoginItem *item, bool accept) {
  checkState(item, false);
  [item offerIfNeeded];
  NSAlert *prompt = item.offer;
  if (!prompt.window.visible || NSApp.modalWindow || prompt.buttons.firstObject.keyEquivalent.length ||
      prompt.window.defaultButtonCell) {
    NSLog(@"Expected a visible, nonmodal offer with no default button, got %@", prompt.window);
    exit(1);
  }
  [prompt.buttons[accept ? 0 : 1] performClick:nil];
  if (prompt.window.visible || item.offer) {
    NSLog(@"The login offer stayed open after the click");
    exit(1);
  }
  checkState(item, accept);
}
} // namespace

int main(int argc, char **argv) {
  @autoreleasepool {
    alarm(30);
    [NSApplication sharedApplication];
    [NSApp finishLaunching];
    TurinLoginItem *item = [TurinLoginItem installedItem];
    if (!item || argc != 2)
      return 1;
    NSMenu *menu = [[NSMenu alloc] init];
    [menu addItem:item];
    NSLog(@"Login item test %s, initial status %ld", argv[1],
          (long)SMAppService.mainAppService.status);
    if (strcmp(argv[1], "decline") == 0) {
      answer(item, false);
    } else if (strcmp(argv[1], "accept") == 0) {
      answer(item, true);
    } else if (strcmp(argv[1], "updated") == 0) {
      [item offerIfNeeded];
      if (item.offer)
        return 1;
      checkState(item, true);
      [menu performActionForItemAtIndex:0];
      checkState(item, false);
    } else if (strcmp(argv[1], "relaunch") == 0) {
      [item offerIfNeeded];
      if (item.offer)
        return 1;
      checkState(item, false);
      [menu performActionForItemAtIndex:0];
      checkState(item, true);
      // Disabling in System Settings should update the checkmark on menu open.
      if (![SMAppService.mainAppService unregisterAndReturnError:nil])
        return 1;
      [item refresh];
      checkState(item, false);
    } else {
      return 1;
    }
  }
}

#import "updater.h"

#import <Sparkle/Sparkle.h>

#include <utility>

@interface TurinUpdater () <SPUUpdaterDelegate, SPUStandardUserDriverDelegate>
@end

@implementation TurinUpdater {
    SPUStandardUpdaterController *_controller;
    NSMenuItem *_check;
    BOOL (^_canRestart)(void);
    std::function<void(bool)> _setRestarting;
    NSTimer *_retry;
}

- (instancetype)initWithMenu:(NSMenu *)menu
                  canRestart:(BOOL (^)(void))canRestart
               setRestarting:(std::function<void(bool)>)setRestarting {
    if ((self = [super init])) {
        _canRestart = [canRestart copy];
        _setRestarting = std::move(setRestarting);
        _controller = [[SPUStandardUpdaterController alloc] initWithUpdaterDelegate:self
                                                                 userDriverDelegate:self];
        _check = [menu addItemWithTitle:@"Check for Updates…"
                                 action:@selector(checkForUpdates:)
                          keyEquivalent:@""];
        _check.target = _controller;
    }
    return self;
}

- (void)dealloc {
    [_retry invalidate];
}

// Menu bar apps can run for weeks. Request a relaunch even for an automatic
// download. Both manual and automatic installs pass through the idle check below.
- (BOOL)updater:(SPUUpdater *)updater
       willInstallUpdateOnQuit:(SUAppcastItem *)item
    immediateInstallationBlock:(void (^)(void))install {
    dispatch_async(dispatch_get_main_queue(), install);
    return YES;
}

- (BOOL)updater:(SPUUpdater *)updater
    shouldPostponeRelaunchForUpdate:(SUAppcastItem *)item
                 untilInvokingBlock:(void (^)(void))install {
    if (_canRestart())
        return NO;
    _check.title = @"Update Pending Until Idle";
    _check.action = nullptr;
    __weak TurinUpdater *weakSelf = self;
    [_retry invalidate];
    _retry = [NSTimer scheduledTimerWithTimeInterval:2
                                             repeats:YES
                                               block:^(NSTimer *timer) {
                                                 TurinUpdater *owner = weakSelf;
                                                 if (owner && owner->_canRestart()) {
                                                     [timer invalidate];
                                                     owner->_retry = nil;
                                                     install();
                                                 }
                                               }];
    return YES;
}

- (void)updaterWillRelaunchApplication:(SPUUpdater *)updater {
    // Don't accept a new capture between the idle check and AppKit termination.
    _setRestarting(true);
}

- (void)updater:(SPUUpdater *)updater didAbortWithError:(NSError *)error {
    [_retry invalidate];
    _retry = nil;
    _check.title = @"Check for Updates…";
    _check.action = @selector(checkForUpdates:);
    _setRestarting(false);
}

// If a scheduled update needs attention, leave it in the menu instead of
// letting Sparkle open a dialog behind the user's other windows.
- (BOOL)supportsGentleScheduledUpdateReminders {
    return YES;
}

- (BOOL)standardUserDriverShouldHandleShowingScheduledUpdate:(SUAppcastItem *)update
                                         andInImmediateFocus:(BOOL)focus {
    return NO;
}

- (void)standardUserDriverWillHandleShowingUpdate:(BOOL)show
                                        forUpdate:(SUAppcastItem *)update
                                            state:(SPUUserUpdateState *)state {
    if (!show)
        _check.title = @"Update Turin…";
}

- (void)standardUserDriverWillFinishUpdateSession {
    if (!_retry)
        _check.title = @"Check for Updates…";
}
@end

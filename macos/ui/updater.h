#pragma once

#import <AppKit/AppKit.h>

#include <functional>

/// Owned by the resident menu bar, never by a CLI client or --self-check.
@interface TurinUpdater : NSObject
- (instancetype)initWithMenu:(NSMenu *)menu
                  canRestart:(BOOL (^)(void))canRestart
               setRestarting:(std::function<void(bool)>)setRestarting;
@end

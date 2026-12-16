#pragma once

#import <AppKit/AppKit.h>

/// The installed app's Open at Login menu item. macOS owns the setting.
@interface TurinLoginItem : NSMenuItem
+ (instancetype)installedItem;
- (void)offerIfNeeded;
- (void)refresh;
@end

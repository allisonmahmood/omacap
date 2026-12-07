/** @fileoverview screen-permission.hpp, all but prewarmScreenCapture(): that
 *  warms the ScreenCaptureKit content capture-macos.mm keeps, so it lives
 *  there with it. */
#include "screen-permission.hpp"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>

bool hasScreenCapturePermission() { return CGPreflightScreenCaptureAccess(); }

void requestScreenCapturePermission() {
  // Its answer is only the state before the prompt: the grant itself happens
  // later, in System Settings.
  CGRequestScreenCaptureAccess();
}

void openScreenCaptureSettings() {
  [NSWorkspace.sharedWorkspace
      openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference."
                                   @"security?Privacy_ScreenCapture"]];
}

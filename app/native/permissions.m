// Microphone and Accessibility permissions, time of day and data folder.
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#include <time.h>
#include "bridge.h"

// 0 not requested, 1 refused, 2 granted
uint32_t ys_mic_permission(void) {
    switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]) {
    case AVAuthorizationStatusAuthorized: return 2;
    case AVAuthorizationStatusNotDetermined: return 0;
    default: return 1;
    }
}
// Answered by the YP_MIC event.
void ys_mic_request(void) {
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL ok) { yp_event(YP_MIC, ok ? 2 : 1, ""); }];
}

// The loop rereads the permission twice a second, but only while awake. macOS announces every
// change to the Accessibility list, so we wake the loop, whether or not the permissions screen is
// open. The list is up to date a moment after the announcement, hence the two wakeups.
static void follow_accessibility(NSNotificationCenter *announcements) {
    [announcements addObserverForName:@"com.apple.accessibility.api" object:nil queue:nil usingBlock:^(NSNotification *n) {
        for (int i = 1; i <= 2; i++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * 600 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ yp_wake_up(); });
    }];
}
uint32_t ys_accessibility(void) {
    static dispatch_once_t one;
    dispatch_once(&one, ^{ follow_accessibility(NSDistributedNotificationCenter.defaultCenter); });
    return AXIsProcessTrusted();
}
uint32_t ys_accessibility_request(void) {
    @autoreleasepool { return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt : @YES}); }
}
static NSURL *settings_panel(uint32_t what) {
    NSString *p = what ? @"Privacy_Accessibility" : @"Privacy_Microphone";
    return [NSURL URLWithString:[@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:p]];
}
// 0 Microphone, 1 Accessibility
void ys_settings(uint32_t what) {
    @autoreleasepool { [NSWorkspace.sharedWorkspace openURL:settings_panel(what)]; }
}

// Unix seconds.
uint64_t ys_time_of_day(void) { return (uint64_t)time(NULL); }
// Minutes since midnight, in the Mac's time zone; -1 if the date is impossible.
int32_t ys_local_minutes(uint64_t ts) {
    time_t t = (time_t)ts;
    struct tm m;
    return localtime_r(&t, &m) ? m.tm_hour * 60 + m.tm_min : -1;
}
// Yada's data folder, under the same HOME as main.blood. Returns the length, 0 if `o` is too small.
size_t ys_data(uint8_t *o, size_t no) {
    @autoreleasepool {
        NSString *d = [(@(getenv("HOME") ?: "").length ? @(getenv("HOME")) : NSHomeDirectory()) stringByAppendingPathComponent:@"Library/Application Support/yada"];
        size_t n = strlen(d.UTF8String);
        if (n > no) return 0;
        memcpy(o, d.UTF8String, n);
        return n;
    }
}

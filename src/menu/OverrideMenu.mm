#import <Foundation/Foundation.h>
#import "menu/OverrideMenu.h"
#import "ui/ModMenuView.h"
#import "fs/VirtualFS.h"
#import "runtime/ScriptBridge.h"

@implementation OverrideMenu

static BOOL _sessionActive = NO;
static BOOL _autoexecRan = NO;

+ (void)runAutoexecIfNeeded {
    if (!_sessionActive || _autoexecRan) {
        return;
    }
    _autoexecRan = YES;
    NSArray<NSString *> *autoScripts = [[OverrideVirtualFS shared] enabledAutoexecScriptPaths];
    [ModMenuManager appendLog:[NSString stringWithFormat:@"Autoexec scan: %lu enabled script(s)", (unsigned long)autoScripts.count]];
    for (NSString *rel in autoScripts) {
        NSString *src = [[OverrideVirtualFS shared] readTextAtRelativePath:rel];
        if (src.length == 0) {
            continue;
        }
        NSString *err = nil;
        if ([[OverrideScriptBridge shared] executeSource:src error:&err]) {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Autoexec queued: %@ (%lu bytes)", rel, (unsigned long)src.length]];
        } else {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Autoexec failed (%@): %@", rel, err ?: @"unknown error"]];
        }
    }
}

+ (void)attemptAttachWithRetries:(NSInteger)remaining {
    if (!_sessionActive) {
        return;
    }
    OverrideScriptBridge *bridge = [OverrideScriptBridge shared];
    if ([bridge attach]) {
        [ModMenuManager appendLog:@"VM backend attached (WaitingHybridScriptsJob)"];
        [self runAutoexecIfNeeded];
        return;
    }
    if (remaining <= 0) {
        [ModMenuManager appendLog:@"VM attach timed out — will retry on Execute"];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self attemptAttachWithRetries:remaining - 1];
    });
}

+ (void)configure {
    OverrideVirtualFS *vfs = [OverrideVirtualFS shared];
    [ModMenuManager appendLog:[NSString stringWithFormat:@"VFS ready at %@", vfs.rootDirectory]];
    [ModMenuManager setOnRunScript:^(NSString *source) {
        if (!source || source.length == 0) {
            [ModMenuManager appendLog:@"Execute skipped: empty source"];
            [ModMenuManager showToast:@"Empty script"];
            return;
        }
        NSString *err = nil;
        if ([[OverrideScriptBridge shared] executeSource:source error:&err]) {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Queued script (%lu bytes)", (unsigned long)source.length]];
            [ModMenuManager showToast:@"Executed"];
        } else {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Execute failed (%lu bytes): %@", (unsigned long)source.length, err ?: @"unknown error"]];
            [ModMenuManager showToast:(err ?: @"Execute failed")];
        }
    }];
}

+ (void)onSessionStarted {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_sessionActive) {
            if (![[OverrideScriptBridge shared] isAttached]) {
                [self attemptAttachWithRetries:20];
            }
            return;
        }
        _sessionActive = YES;
        _autoexecRan = NO;
        [ModMenuManager appendLog:@"Game session started (menu attached)"];
        [self attemptAttachWithRetries:60];
    });
}

+ (void)onSessionEnded {
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([[OverrideScriptBridge shared] isInGameSession]) {
            if (![[OverrideScriptBridge shared] isAttached]) {
                [self attemptAttachWithRetries:20];
            }
            return;
        }
        _sessionActive = NO;
        _autoexecRan = NO;
        [[OverrideScriptBridge shared] detach];
        [ModMenuManager appendLog:@"Game session ended (menu detached)"];
        [ModMenuManager unloadMenu];
    });
}

@end

#import <Foundation/Foundation.h>
#import "menu/OverrideMenu.h"
#import "ui/ModMenuView.h"
#import "fs/VirtualFS.h"
#import "runtime/bridge/ScriptBridge.h"

@implementation OverrideMenu

static BOOL _sessionActive = NO;
static BOOL _autoexecRan = NO;
static NSUInteger _attachGen = 0;
static NSUInteger _endGen = 0;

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

+ (void)attemptAttachWithRetries:(NSInteger)remaining generation:(NSUInteger)gen {
    if (!_sessionActive || gen != _attachGen) {
        return;
    }
    OverrideScriptBridge *bridge = [OverrideScriptBridge shared];
    if ([bridge attach]) {
        [ModMenuManager appendLog:@"VM backend attached (WaitingHybridScriptsJob)"];
        [self runAutoexecIfNeeded];
        return;
    }
    if (remaining <= 0) {
        NSString *diag = [bridge lastAttachDiagnostic];
        [ModMenuManager appendLog:[NSString stringWithFormat:@"VM attach timed out (%@)", diag ?: @"no diag"]];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self attemptAttachWithRetries:remaining - 1 generation:gen];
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
        OverrideScriptBridge *bridge = [OverrideScriptBridge shared];
        BOOL alreadyAttached = [bridge isAttached];
        NSString *err = nil;
        if ([bridge executeSource:source error:&err]) {
            if (alreadyAttached) {
                [ModMenuManager appendLog:[NSString stringWithFormat:@"Queued script (%lu bytes)", (unsigned long)source.length]];
                [ModMenuManager showToast:@"Executed"];
            } else {
                NSString *diag = [bridge lastAttachDiagnostic];
                [ModMenuManager appendLog:[NSString stringWithFormat:@"Queued script (%lu bytes) — VM attaching (%@)", (unsigned long)source.length, diag ?: @"retrying"]];
                [ModMenuManager showToast:@"Queued (attaching VM)"];
            }
        } else {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Execute failed (%lu bytes): %@", (unsigned long)source.length, err ?: @"unknown error"]];
            [ModMenuManager showToast:(err ?: @"Execute failed")];
        }
    }];
}

+ (void)onSessionStarted {
    dispatch_async(dispatch_get_main_queue(), ^{
        _endGen++;
        if (_sessionActive) {
            if (![[OverrideScriptBridge shared] isAttached]) {
                _attachGen++;
                [self attemptAttachWithRetries:30 generation:_attachGen];
            }
            return;
        }
        _sessionActive = YES;
        _autoexecRan = NO;
        _attachGen++;
        [ModMenuManager appendLog:@"Game session started (menu attached)"];
        [self attemptAttachWithRetries:60 generation:_attachGen];
    });
}

+ (void)finishSessionEnded {
    _sessionActive = NO;
    _autoexecRan = NO;
    _attachGen++;
    [[OverrideScriptBridge shared] detach];
    [ModMenuManager appendLog:@"Game session ended (menu detached)"];
    [ModMenuManager unloadMenu];
}

+ (void)scheduleSessionEndCheck:(NSInteger)remaining generation:(NSUInteger)gen {
    if (gen != _endGen) {
        return;
    }
    if (![[OverrideScriptBridge shared] isInGameSession]) {
        [self finishSessionEnded];
        return;
    }
    if (remaining <= 0) {
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self scheduleSessionEndCheck:remaining - 1 generation:gen];
    });
}

+ (void)onSessionEnded {
    dispatch_async(dispatch_get_main_queue(), ^{
        _endGen++;
        NSUInteger gen = _endGen;
        if (![[OverrideScriptBridge shared] isInGameSession]) {
            [self finishSessionEnded];
            return;
        }
        [self scheduleSessionEndCheck:16 generation:gen];
    });
}

@end

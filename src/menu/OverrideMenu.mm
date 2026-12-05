#import <UIKit/UIKit.h>
#import "menu/OverrideMenu.h"
#import "ui/ModMenuView.h"

@implementation OverrideMenu

+ (void)configure {
    [ModMenuManager setTitle:@"Override"];

    [ModMenuManager addTab:@"Home"];
    [ModMenuManager addTab:@"Settings"];

    [ModMenuManager addLabel:@"Override is active" toTab:@"Home"];

    [ModMenuManager addButton:@"Test Action" toTab:@"Home" onTap:^{
        NSLog(@"[Override] Test Action tapped");
    }];

    [ModMenuManager addToggle:@"Example Toggle" toTab:@"Home" initial:NO onChange:^(BOOL enabled) {
        NSLog(@"[Override] Toggle: %d", enabled);
    }];

    [ModMenuManager addSlider:@"Example Slider" toTab:@"Home" min:1.0f max:5.0f initial:1.0f onChange:^(float value) {
        NSLog(@"[Override] Slider: %.1f", value);
    }];

    [ModMenuManager addButton:@"Minimize Menu" toTab:@"Settings" onTap:^{
        [ModMenuManager hideMenu];
    }];

    [ModMenuManager addButton:@"Unload Menu" toTab:@"Settings" onTap:^{
        [ModMenuManager unloadMenu];
    }];
}

@end

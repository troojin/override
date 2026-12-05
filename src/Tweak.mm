#import "hooks/Hooks.h"
#import "menu/OverrideMenu.h"

__attribute__((constructor))
static void initModMenu(void) {
    [OverrideMenu configure];
    installHooks();
}

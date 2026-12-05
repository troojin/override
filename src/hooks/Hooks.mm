#import <mach-o/dyld.h>
#import <substrate.h>
#import "hooks/Hooks.h"
#import "ui/ModMenuView.h"

static uintptr_t imageBase(void) {
    static uintptr_t base = 0;
    if (base == 0) {
        base = (uintptr_t)_dyld_get_image_header(0);
    }
    return base;
}

void hookOffset(uintptr_t offset, void *replacement, void **original) {
    MSHookFunction((void *)(imageBase() + offset), replacement, original);
}

static void (*orig_onGameDataModelLoadedSwapSurface)(void *self);
static void (*orig_leaveUGCGameInternal)(void *self, uint64_t param_2, int param_3, void *param_4);

static void hook_onGameDataModelLoadedSwapSurface(void *self) {
    uint8_t ready = *(uint8_t *)((uintptr_t)self + 0x740);
    void *dm = *(void **)((uintptr_t)self + 0x728);
    uint8_t hasSurface = *(uint8_t *)((uintptr_t)self + 0xa70) & 1;

    orig_onGameDataModelLoadedSwapSurface(self);

    if (ready == 1 && dm != NULL && hasSurface != 0) {
        [ModMenuManager showMenu];
    }
}

static void hook_leaveUGCGameInternal(void *self, uint64_t param_2, int param_3, void *param_4) {
    [ModMenuManager unloadMenu];
    orig_leaveUGCGameInternal(self, param_2, param_3, param_4);
}

void installHooks(void) {
    hookOffset(0x0013d518, (void *)hook_onGameDataModelLoadedSwapSurface, (void **)&orig_onGameDataModelLoadedSwapSurface);
    hookOffset(0x0013b074, (void *)hook_leaveUGCGameInternal, (void **)&orig_leaveUGCGameInternal);
}

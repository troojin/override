#import <stdint.h>

void installHooks(void);
void hookOffset(uintptr_t offset, void *replacement, void **original);

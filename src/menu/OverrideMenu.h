#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface OverrideMenu : NSObject

+ (void)configure;
+ (void)onSessionStarted;
+ (void)onSessionEnded;

@end

NS_ASSUME_NONNULL_END

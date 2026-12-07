#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface OverrideScriptBridge : NSObject

+ (instancetype)shared;
- (BOOL)attach;
- (void)detach;
- (BOOL)isAttached;
- (BOOL)isInGameSession;
- (BOOL)executeSource:(NSString *)source error:(NSString * _Nullable * _Nullable)errorOut;

@end

NS_ASSUME_NONNULL_END

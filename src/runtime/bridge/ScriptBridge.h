#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AethericScriptBridge : NSObject

+ (instancetype)shared;
- (BOOL)attach;
- (void)detach;
- (BOOL)isAttached;
- (BOOL)isInGameSession;
- (BOOL)executeSource:(NSString *)source error:(NSString * _Nullable * _Nullable)errorOut;
- (nullable NSString *)lastAttachDiagnostic;

@end

NS_ASSUME_NONNULL_END

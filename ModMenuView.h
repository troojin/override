#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface ModMenuManager : NSObject

+ (void)setup;
+ (void)showMenu;
+ (void)hideMenu;
+ (void)toggleMenu;
+ (void)unloadMenu;

+ (void)setTitle:(NSString *)title;
+ (void)addTab:(NSString *)tabName;
+ (void)addLabel:(NSString *)text toTab:(NSString *)tabName;
+ (void)addButton:(NSString *)title toTab:(NSString *)tabName onTap:(void (^)(void))onTap;
+ (void)addToggle:(NSString *)title toTab:(NSString *)tabName initial:(BOOL)initial onChange:(void (^)(BOOL enabled))onChange;
+ (void)addSlider:(NSString *)title toTab:(NSString *)tabName min:(float)min max:(float)max initial:(float)initial onChange:(void (^)(float value))onChange;

@end

NS_ASSUME_NONNULL_END

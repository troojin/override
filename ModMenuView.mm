#import "ModMenuView.h"

@interface ModMenuItem : NSObject
@property (nonatomic, assign) NSInteger kind;
@property (nonatomic, copy) NSString *tabName;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) BOOL initialBool;
@property (nonatomic, assign) float minVal;
@property (nonatomic, assign) float maxVal;
@property (nonatomic, assign) float initialFloat;
@property (nonatomic, copy, nullable) void (^tapBlock)(void);
@property (nonatomic, copy, nullable) void (^toggleBlock)(BOOL);
@property (nonatomic, copy, nullable) void (^sliderBlock)(float);
@end

@implementation ModMenuItem
@end

@interface ModMenuWindow : UIWindow
@end

@implementation ModMenuWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hitView = [super hitTest:point withEvent:event];
    if (hitView == self || hitView == self.rootViewController.view) {
        return nil;
    }
    return hitView;
}

@end

@interface ModMenuActionTarget : NSObject
@property (nonatomic, strong) ModMenuItem *item;
@property (nonatomic, weak) UILabel *valueLabel;
@end

@implementation ModMenuActionTarget

- (void)buttonTapped {
    if (self.item.tapBlock) {
        self.item.tapBlock();
    }
}

- (void)switchChanged:(UISwitch *)sender {
    if (self.item.toggleBlock) {
        self.item.toggleBlock(sender.isOn);
    }
}

- (void)sliderChanged:(UISlider *)sender {
    if (self.valueLabel) {
        self.valueLabel.text = [NSString stringWithFormat:@"%.1f", sender.value];
    }
    if (self.item.sliderBlock) {
        self.item.sliderBlock(sender.value);
    }
}

@end

@interface ModMenuViewController : UIViewController

@property (nonatomic, strong) UIView *menuCard;
@property (nonatomic, strong) UIButton *floatingButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIStackView *tabBarStack;
@property (nonatomic, strong) UIStackView *stackView;
@property (nonatomic, strong) NSMutableArray<ModMenuActionTarget *> *targets;
@property (nonatomic, copy) NSString *selectedTab;
@property (nonatomic, strong) NSArray<NSString *> *cachedTabs;
@property (nonatomic, strong) NSArray<ModMenuItem *> *cachedItems;
@property (nonatomic, copy) NSString *cachedTitle;

- (void)rebuildWithTabs:(NSArray<NSString *> *)tabs items:(NSArray<ModMenuItem *> *)items title:(NSString *)title;
- (void)showMenuPanel;
- (void)hideMenuPanel;
- (void)toggleMenuPanel;

@end

@implementation ModMenuViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    self.targets = [NSMutableArray array];
    [self setupFloatingButton];
    [self setupMenuCard];
}

- (void)setupFloatingButton {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(24, 120, 48, 48);
    button.backgroundColor = [UIColor colorWithRed:0.11 green:0.12 blue:0.16 alpha:0.92];
    button.layer.cornerRadius = 24;
    button.layer.borderWidth = 1.5;
    button.layer.borderColor = [UIColor colorWithRed:0.35 green:0.65 blue:1.0 alpha:0.9].CGColor;
    [button setTitle:@"OVR" forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [button addTarget:self action:@selector(toggleMenuPanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [button addGestureRecognizer:pan];

    [self.view addSubview:button];
    self.floatingButton = button;
}

- (void)setupMenuCard {
    CGFloat width = 300;
    CGFloat height = 340;
    CGRect bounds = self.view.bounds;

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(
        (bounds.size.width - width) / 2.0,
        (bounds.size.height - height) / 2.0,
        width,
        height
    )];
    card.backgroundColor = [UIColor colorWithRed:0.09 green:0.10 blue:0.13 alpha:0.95];
    card.layer.cornerRadius = 14;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    card.hidden = YES;

    UIPanGestureRecognizer *cardPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [card addGestureRecognizer:cardPan];

    UILabel *titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, width - 64, 24)];
    titleLabel.text = @"Override";
    titleLabel.textColor = [UIColor whiteColor];
    titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [card addSubview:titleLabel];
    self.titleLabel = titleLabel;

    UIButton *closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    closeButton.frame = CGRectMake(width - 44, 8, 32, 32);
    [closeButton setTitle:@"✕" forState:UIControlStateNormal];
    [closeButton setTitleColor:[UIColor colorWithWhite:0.75 alpha:1.0] forState:UIControlStateNormal];
    closeButton.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [closeButton addTarget:self action:@selector(hideMenuPanel) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:closeButton];

    UIStackView *tabBar = [[UIStackView alloc] initWithFrame:CGRectMake(16, 44, width - 32, 30)];
    tabBar.axis = UILayoutConstraintAxisHorizontal;
    tabBar.distribution = UIStackViewDistributionFillEqually;
    tabBar.spacing = 6;
    [card addSubview:tabBar];
    self.tabBarStack = tabBar;

    UIView *divider = [[UIView alloc] initWithFrame:CGRectMake(16, 82, width - 32, 1)];
    divider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.1];
    [card addSubview:divider];

    UIScrollView *scrollView = [[UIScrollView alloc] initWithFrame:CGRectMake(16, 92, width - 32, height - 106)];
    scrollView.showsVerticalScrollIndicator = YES;
    [card addSubview:scrollView];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scrollView addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.trailingAnchor],
        [stack.widthAnchor constraintEqualToAnchor:scrollView.frameLayoutGuide.widthAnchor]
    ]];

    self.stackView = stack;

    [self.view addSubview:card];
    self.menuCard = card;
}

- (void)rebuildWithTabs:(NSArray<NSString *> *)tabs items:(NSArray<ModMenuItem *> *)items title:(NSString *)title {
    self.cachedTabs = tabs;
    self.cachedItems = items;
    self.cachedTitle = title;

    if (!self.selectedTab || ![tabs containsObject:self.selectedTab]) {
        self.selectedTab = tabs.firstObject ?: @"Home";
    }

    self.titleLabel.text = title ?: @"Override";

    for (UIView *sub in self.tabBarStack.arrangedSubviews) {
        [self.tabBarStack removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }

    NSArray<NSString *> *displayTabs = tabs.count > 0 ? tabs : @[@"Home"];
    for (NSInteger i = 0; i < displayTabs.count; i++) {
        NSString *tab = displayTabs[i];
        BOOL active = [tab isEqualToString:self.selectedTab];
        UIButton *tabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        [tabBtn setTitle:tab forState:UIControlStateNormal];
        tabBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:active ? UIFontWeightBold : UIFontWeightMedium];
        [tabBtn setTitleColor:active ? [UIColor whiteColor] : [UIColor colorWithWhite:0.65 alpha:1.0] forState:UIControlStateNormal];
        tabBtn.backgroundColor = active
            ? [UIColor colorWithRed:0.20 green:0.45 blue:0.85 alpha:0.9]
            : [UIColor colorWithWhite:1.0 alpha:0.06];
        tabBtn.layer.cornerRadius = 7;
        tabBtn.tag = i;
        [tabBtn addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.tabBarStack addArrangedSubview:tabBtn];
    }

    for (UIView *sub in self.stackView.arrangedSubviews) {
        [self.stackView removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }
    [self.targets removeAllObjects];

    for (ModMenuItem *item in items) {
        if (![item.tabName isEqualToString:self.selectedTab]) {
            continue;
        }

        ModMenuActionTarget *target = [[ModMenuActionTarget alloc] init];
        target.item = item;
        [self.targets addObject:target];

        if (item.kind == 3) {
            UILabel *info = [[UILabel alloc] init];
            info.text = item.title;
            info.textColor = [UIColor colorWithWhite:0.75 alpha:1.0];
            info.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
            info.numberOfLines = 0;
            [self.stackView addArrangedSubview:info];
        } else if (item.kind == 0) {
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
            btn.backgroundColor = [UIColor colorWithRed:0.20 green:0.45 blue:0.85 alpha:0.9];
            btn.layer.cornerRadius = 8;
            [btn setTitle:item.title forState:UIControlStateNormal];
            [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            btn.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
            [btn.heightAnchor constraintEqualToConstant:36].active = YES;
            [btn addTarget:target action:@selector(buttonTapped) forControlEvents:UIControlEventTouchUpInside];
            [self.stackView addArrangedSubview:btn];
        } else if (item.kind == 1) {
            UIView *row = [[UIView alloc] init];
            [row.heightAnchor constraintEqualToConstant:34].active = YES;

            UILabel *label = [[UILabel alloc] init];
            label.text = item.title;
            label.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
            label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
            label.translatesAutoresizingMaskIntoConstraints = NO;

            UISwitch *toggle = [[UISwitch alloc] init];
            toggle.on = item.initialBool;
            toggle.onTintColor = [UIColor colorWithRed:0.35 green:0.65 blue:1.0 alpha:1.0];
            toggle.translatesAutoresizingMaskIntoConstraints = NO;
            [toggle addTarget:target action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];

            [row addSubview:label];
            [row addSubview:toggle];
            [NSLayoutConstraint activateConstraints:@[
                [label.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
                [label.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
                [toggle.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
                [toggle.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
                [label.trailingAnchor constraintLessThanOrEqualToAnchor:toggle.leadingAnchor constant:-8]
            ]];
            [self.stackView addArrangedSubview:row];
        } else if (item.kind == 2) {
            UIView *box = [[UIView alloc] init];
            [box.heightAnchor constraintEqualToConstant:54].active = YES;

            UILabel *label = [[UILabel alloc] init];
            label.text = item.title;
            label.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
            label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
            label.translatesAutoresizingMaskIntoConstraints = NO;

            UILabel *valLabel = [[UILabel alloc] init];
            valLabel.text = [NSString stringWithFormat:@"%.1f", item.initialFloat];
            valLabel.textColor = [UIColor colorWithRed:0.35 green:0.65 blue:1.0 alpha:1.0];
            valLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
            valLabel.translatesAutoresizingMaskIntoConstraints = NO;
            target.valueLabel = valLabel;

            UISlider *slider = [[UISlider alloc] init];
            slider.minimumValue = item.minVal;
            slider.maximumValue = item.maxVal;
            slider.value = item.initialFloat;
            slider.minimumTrackTintColor = [UIColor colorWithRed:0.35 green:0.65 blue:1.0 alpha:1.0];
            slider.translatesAutoresizingMaskIntoConstraints = NO;
            [slider addTarget:target action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];

            [box addSubview:label];
            [box addSubview:valLabel];
            [box addSubview:slider];
            [NSLayoutConstraint activateConstraints:@[
                [label.topAnchor constraintEqualToAnchor:box.topAnchor],
                [label.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
                [valLabel.topAnchor constraintEqualToAnchor:box.topAnchor],
                [valLabel.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
                [slider.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
                [slider.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
                [slider.bottomAnchor constraintEqualToAnchor:box.bottomAnchor]
            ]];
            [self.stackView addArrangedSubview:box];
        }
    }
}

- (void)tabTapped:(UIButton *)sender {
    NSArray<NSString *> *tabs = self.cachedTabs.count > 0 ? self.cachedTabs : @[@"Home"];
    if (sender.tag >= 0 && sender.tag < tabs.count) {
        self.selectedTab = tabs[sender.tag];
        [self rebuildWithTabs:self.cachedTabs items:self.cachedItems title:self.cachedTitle];
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    CGPoint translation = [pan translationInView:self.view];
    CGPoint center = pan.view.center;
    pan.view.center = CGPointMake(center.x + translation.x, center.y + translation.y);
    [pan setTranslation:CGPointZero inView:self.view];
}

- (void)showMenuPanel {
    self.menuCard.hidden = NO;
}

- (void)hideMenuPanel {
    self.menuCard.hidden = YES;
}

- (void)toggleMenuPanel {
    self.menuCard.hidden = !self.menuCard.hidden;
}

@end

@implementation ModMenuManager

static ModMenuWindow *_overlayWindow = nil;
static ModMenuViewController *_menuVC = nil;
static NSMutableArray<NSString *> *_tabs = nil;
static NSMutableArray<ModMenuItem *> *_items = nil;
static NSString *_menuTitle = @"Override";

+ (NSMutableArray<NSString *> *)tabs {
    if (!_tabs) {
        _tabs = [NSMutableArray array];
    }
    return _tabs;
}

+ (NSMutableArray<ModMenuItem *> *)items {
    if (!_items) {
        _items = [NSMutableArray array];
    }
    return _items;
}

+ (void)refreshUI {
    if (_menuVC) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [_menuVC rebuildWithTabs:[self tabs] items:[self items] title:_menuTitle];
        });
    }
}

+ (void)setTitle:(NSString *)title {
    _menuTitle = [title copy];
    [self refreshUI];
}

+ (void)addTab:(NSString *)tabName {
    if (![[self tabs] containsObject:tabName]) {
        [[self tabs] addObject:tabName];
        [self refreshUI];
    }
}

+ (void)ensureTab:(NSString *)tabName {
    if (![[self tabs] containsObject:tabName]) {
        [[self tabs] addObject:tabName];
    }
}

+ (void)addLabel:(NSString *)text toTab:(NSString *)tabName {
    [self ensureTab:tabName];
    ModMenuItem *item = [[ModMenuItem alloc] init];
    item.kind = 3;
    item.tabName = tabName;
    item.title = text;
    [[self items] addObject:item];
    [self refreshUI];
}

+ (void)addButton:(NSString *)title toTab:(NSString *)tabName onTap:(void (^)(void))onTap {
    [self ensureTab:tabName];
    ModMenuItem *item = [[ModMenuItem alloc] init];
    item.kind = 0;
    item.tabName = tabName;
    item.title = title;
    item.tapBlock = onTap;
    [[self items] addObject:item];
    [self refreshUI];
}

+ (void)addToggle:(NSString *)title toTab:(NSString *)tabName initial:(BOOL)initial onChange:(void (^)(BOOL))onChange {
    [self ensureTab:tabName];
    ModMenuItem *item = [[ModMenuItem alloc] init];
    item.kind = 1;
    item.tabName = tabName;
    item.title = title;
    item.initialBool = initial;
    item.toggleBlock = onChange;
    [[self items] addObject:item];
    [self refreshUI];
}

+ (void)addSlider:(NSString *)title toTab:(NSString *)tabName min:(float)min max:(float)max initial:(float)initial onChange:(void (^)(float))onChange {
    [self ensureTab:tabName];
    ModMenuItem *item = [[ModMenuItem alloc] init];
    item.kind = 2;
    item.tabName = tabName;
    item.title = title;
    item.minVal = min;
    item.maxVal = max;
    item.initialFloat = initial;
    item.sliderBlock = onChange;
    [[self items] addObject:item];
    [self refreshUI];
}

+ (UIWindowScene *)activeWindowScene {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
        }
    }
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

+ (void)setup {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_overlayWindow != nil) {
            return;
        }

        UIWindowScene *scene = [self activeWindowScene];
        if (scene) {
            _overlayWindow = [[ModMenuWindow alloc] initWithWindowScene:scene];
            _overlayWindow.frame = scene.coordinateSpace.bounds;
        } else {
            _overlayWindow = [[ModMenuWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        }

        _menuVC = [[ModMenuViewController alloc] init];
        _overlayWindow.rootViewController = _menuVC;
        _overlayWindow.windowLevel = UIWindowLevelAlert + 100;
        _overlayWindow.backgroundColor = [UIColor clearColor];
        _overlayWindow.hidden = NO;
        [_menuVC view];
        [_menuVC rebuildWithTabs:[self tabs] items:[self items] title:_menuTitle];
    });
}

+ (void)showMenu {
    [self setup];
    dispatch_async(dispatch_get_main_queue(), ^{
        [_menuVC showMenuPanel];
    });
}

+ (void)hideMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        [_menuVC hideMenuPanel];
    });
}

+ (void)toggleMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        [_menuVC toggleMenuPanel];
    });
}

+ (void)unloadMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_overlayWindow) {
            _overlayWindow.hidden = YES;
            _overlayWindow.rootViewController = nil;
            _overlayWindow = nil;
            _menuVC = nil;
        }
    });
}

@end

// SleepTimerPill
// YTPlus shows its sleep timer's countdown in YouTube's purple slim status bar (YTSlimStatusBarView) along the bottom of
// the screen, over the full screen player's controls. With the Liquid Glass player on, that bar isn't shown; instead,
// while the timer runs, the full screen player shows the countdown in a glass pill at the bottom left, just right of
// YouTube's like / dislike / comments / save pill (in YTFullscreenActionsView, so it fades with the controls). Tapping it
// opens YTPlus's own sleep timer options.
// YTPlus's timer: +[YTPSleepTimer sharedTimer], -isRunning, -remainingSeconds, -showOptions:, and the bar's
// -showSlimBarWithTitle:image:color:style: / -updateSlimBarTitle:style:.
//
// Pure Objective-C runtime: no CydiaSubstrate / ElleKit dependency.

#import "Common.h"

static CGFloat const STPGap = 8.0;      // between YouTube's pill and ours
static CGFloat const STPPadding = 14.0; // inside ours, each side
static CGFloat const STPIconGap = 6.0;  // icon to countdown

@interface YTGSleepPill : UIControl
@property (nonatomic, strong) UIView *glass;
@property (nonatomic, strong) UIImageView *icon;
@property (nonatomic, strong) UILabel *label;
@property (nonatomic, weak) UIView *actions; // its YTFullscreenActionsView
@end

static id STPTimer(void) {
    Class timerClass = NSClassFromString(@"YTPSleepTimer");
    SEL sharedSel = NSSelectorFromString(@"sharedTimer");
    return [timerClass respondsToSelector:sharedSel] ? ((id (*)(id, SEL))objc_msgSend)(timerClass, sharedSel) : nil;
}

static BOOL STPRunning(id timer) {
    SEL runningSel = NSSelectorFromString(@"isRunning");
    return [timer respondsToSelector:runningSel] && ((BOOL (*)(id, SEL))objc_msgSend)(timer, runningSel);
}

static double STPRemaining(id timer) {
    SEL remainingSel = NSSelectorFromString(@"remainingSeconds");
    return [timer respondsToSelector:remainingSel] ? ((double (*)(id, SEL))objc_msgSend)(timer, remainingSel) : -1.0;
}

// 9:26, or 1:02:03 from an hour.
static NSString *STPFormat(double seconds) {
    long total = (long)ceil(MAX(0.0, seconds));
    long hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60;
    return hours > 0 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", hours, minutes, secs]
                     : [NSString stringWithFormat:@"%ld:%02ld", minutes, secs];
}

// The same glass as YouTube's player pills (PlayerGlass.m gives every YTFrostedGlassView iOS's glass).
static UIView *STPMakeGlass(void) {
    Class glassClass = NSClassFromString(@"YTFrostedGlassView");
    SEL styleSel = NSSelectorFromString(@"frostedGlassBlurEffectStyle");
    SEL initSel = NSSelectorFromString(@"initWithBlurEffectStyle:alpha:");
    if (glassClass == Nil || ![glassClass respondsToSelector:styleSel] || ![glassClass instancesRespondToSelector:initSel]) return nil;
    NSInteger style = ((NSInteger (*)(id, SEL))objc_msgSend)(glassClass, styleSel);
    UIView *glass = ((id (*)(id, SEL, NSInteger, CGFloat))objc_msgSend)([glassClass alloc], initSel, style, 1.0);
    glass.userInteractionEnabled = NO;
    return glass;
}

static NSHashTable<YTGSleepPill *> *STPPills;  // every pill made (weak)
static NSHashTable<UIView *> *STPActionsViews;  // every YTFullscreenActionsView laid out (weak)
static NSTimer *STPTicker;                    // updates them each second while one is on screen
static void STPUpdatePill(YTGSleepPill *pill);
static void STPPlace(UIView *actions, YTGSleepPill *pill);

static void STPTick(void) {
    BOOL shown = NO;
    for (YTGSleepPill *pill in STPPills.allObjects) {
        if (pill.window == nil) continue;
        if (pill.actions) STPPlace(pill.actions, pill);
        else STPUpdatePill(pill);
        shown = YES;
    }
    if (!shown) {
        [STPTicker invalidate];
        STPTicker = nil;
    }
}

static void STPStartTicker(void) {
    if (STPTicker) return;
    STPTicker = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(__unused NSTimer *t) { STPTick(); }];
    STPTicker.tolerance = 0.1;
    [NSRunLoop.mainRunLoop addTimer:STPTicker forMode:NSRunLoopCommonModes];
}

@implementation YTGSleepPill

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _glass = STPMakeGlass();
        if (_glass) [self addSubview:_glass];
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:15.0 weight:UIImageSymbolWeightSemibold];
        _icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"moon.zzz.fill" withConfiguration:config]];
        _icon.tintColor = UIColor.whiteColor;
        _icon.contentMode = UIViewContentModeCenter;
        [self addSubview:_icon];
        _label = [UILabel new];
        _label.font = [UIFont monospacedDigitSystemFontOfSize:15.0 weight:UIFontWeightSemibold];
        _label.textColor = UIColor.whiteColor;
        [self addSubview:_label];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        [self addTarget:self action:@selector(ytg_tapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return self;
}

- (CGSize)sizeThatFits:(CGSize)size {
    CGSize text = [self.label sizeThatFits:CGSizeMake(CGFLOAT_MAX, size.height)];
    CGFloat icon = self.icon.image.size.width;
    return CGSizeMake(ceil(STPPadding * 2.0 + icon + STPIconGap + text.width), size.height);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGFloat height = CGRectGetHeight(bounds);
    self.glass.frame = bounds;
    SEL radiusSel = NSSelectorFromString(@"setCornerRadius:");
    if ([self.glass respondsToSelector:radiusSel]) ((void (*)(id, SEL, CGFloat))objc_msgSend)(self.glass, radiusSel, height / 2.0);
    else self.glass.layer.cornerRadius = height / 2.0;
    CGFloat iconWidth = self.icon.image.size.width;
    self.icon.frame = CGRectMake(STPPadding, 0.0, iconWidth, height);
    CGFloat labelX = STPPadding + iconWidth + STPIconGap;
    self.label.frame = CGRectMake(labelX, 0.0, MAX(0.0, CGRectGetWidth(bounds) - labelX - STPPadding), height);
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.6 : 1.0;
}

// YTPlus's options for a running timer (turn off, change it).
- (void)ytg_tapped {
    id timer = STPTimer();
    SEL optionsSel = NSSelectorFromString(@"showOptions:");
    if ([timer respondsToSelector:optionsSel]) ((void (*)(id, SEL, id))objc_msgSend)(timer, optionsSel, self);
}

@end

static void STPUpdatePill(YTGSleepPill *pill) {
    id timer = STPTimer();
    double remaining = STPRunning(timer) ? STPRemaining(timer) : -1.0;
    BOOL show = remaining >= 0.0;
    if (pill.hidden == show) pill.hidden = !show;
    if (!show) return;
    NSString *text = STPFormat(remaining);
    if (![pill.label.text isEqualToString:text]) {
        pill.label.text = text;
        pill.accessibilityLabel = [@"Sleep timer " stringByAppendingString:text];
    }
}

static const void *STPPillKey = &STPPillKey; // YTFullscreenActionsView -> its pill

// YouTube's glass on the left half of the actions view (like / dislike / comments / save; YouTube sometimes splits them
// into more than one pill), in no order.
static void STPLeftGlasses(UIView *view, UIView *root, Class glassClass, int depth, NSMutableArray<UIView *> *found) {
    for (UIView *subview in view.subviews) {
        if (subview.hidden || [subview isKindOfClass:YTGSleepPill.class]) continue;
        if ([subview isKindOfClass:glassClass]) {
            CGRect frame = [subview convertRect:subview.bounds toView:root];
            if (CGRectGetWidth(frame) >= 40.0 && CGRectGetMidX(frame) < CGRectGetMidX(root.bounds)) [found addObject:subview];
        } else if (depth > 0) {
            STPLeftGlasses(subview, root, glassClass, depth - 1, found);
        }
    }
}

static IMP OriginalActionsLayout;

// Beside the rightmost of YouTube's left pills, inside the leftmost one's node view so it fades with them. Done on every
// layout of the actions view and every second: YouTube widens its pill later (a like count loading) without laying the
// actions view out again.
static void STPPlace(UIView *actions, YTGSleepPill *pill) {
    static Class glassClass;
    if (glassClass == Nil) glassClass = NSClassFromString(@"YTFrostedGlassView");
    NSMutableArray<UIView *> *glasses = [NSMutableArray array];
    if (glassClass) STPLeftGlasses(actions, actions, glassClass, 5, glasses);
    UIView *first = nil;
    CGRect left = CGRectNull;
    for (UIView *glass in glasses) {
        CGRect frame = [glass convertRect:glass.bounds toView:actions];
        if (first == nil || CGRectGetMinX(frame) < CGRectGetMinX([first convertRect:first.bounds toView:actions])) first = glass;
        left = CGRectUnion(left, frame);
    }
    if (first == nil) {
        pill.hidden = YES;
        return;
    }
    UIView *holder = first.superview.superview ?: actions;
    if (pill.superview != holder) [holder addSubview:pill];
    else if (holder.subviews.lastObject != pill) [holder bringSubviewToFront:pill];
    STPUpdatePill(pill);
    if (pill.hidden) return;
    CGRect firstFrame = [first convertRect:first.bounds toView:holder];
    CGFloat maxX = CGRectGetMaxX([actions convertRect:left toView:holder]);
    CGSize size = [pill sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGRectGetHeight(firstFrame))];
    CGRect frame = CGRectMake(maxX + STPGap, CGRectGetMinY(firstFrame), size.width, CGRectGetHeight(firstFrame));
    if (!CGRectEqualToRect(pill.frame, frame)) pill.frame = frame;
    STPStartTicker();
}

static void STPActionsLayout(UIView *self, SEL _cmd) {
    if (OriginalActionsLayout) ((void (*)(id, SEL))OriginalActionsLayout)(self, _cmd);
    if (STPActionsViews == nil) STPActionsViews = [NSHashTable weakObjectsHashTable];
    [STPActionsViews addObject:self];
    YTGSleepPill *pill = objc_getAssociatedObject(self, STPPillKey);
    if (pill == nil) {
        if (!STPRunning(STPTimer())) return;
        pill = [[YTGSleepPill alloc] initWithFrame:CGRectZero];
        pill.actions = self;
        objc_setAssociatedObject(self, STPPillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (STPPills == nil) STPPills = [NSHashTable weakObjectsHashTable];
        [STPPills addObject:pill];
    }
    STPPlace(self, pill);
}

// YTPlus's purple bar: not shown (the pill stands in for it in full screen).
static void STPShowSlimBar(__unused id self, __unused SEL _cmd, __unused id title, __unused id image, __unused id color, __unused unsigned long long style) {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIView *actions in STPActionsViews.allObjects) [actions setNeedsLayout]; // a timer started in full screen
    });
}

static void STPUpdateSlimBar(__unused id self, __unused SEL _cmd, __unused id title, __unused unsigned long long style) {}

__attribute__((constructor)) static void STPInit(void) {
    if (!YTGFeatureEnabled(YTGPlayerKey)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        Class timerClass = NSClassFromString(@"YTPSleepTimer");
        Class actionsClass = NSClassFromString(@"YTFullscreenActionsView");
        if (timerClass == Nil || actionsClass == Nil) return; // YTPlus or YouTube's full screen actions aren't there
        if (!TBHHookMethod(actionsClass, @"layoutSubviews", (IMP)STPActionsLayout, &OriginalActionsLayout)) return;
        TBHHookMethod(timerClass, @"showSlimBarWithTitle:image:color:style:", (IMP)STPShowSlimBar, NULL);
        TBHHookMethod(timerClass, @"updateSlimBarTitle:style:", (IMP)STPUpdateSlimBar, NULL);
    });
}

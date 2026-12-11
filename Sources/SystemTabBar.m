// SystemTabBar
// iOS 26's own Liquid Glass tab bar in place of YouTube's (and YTPlus's), so everything about it is native: the glass,
// the touch response, the selection bubble, and Search (Search: Separate) as the system's own circle beside the bar.
// Built as Vitrine's system tab bar is: a UITabBarController of ours stands over YouTube's whole app view, with empty,
// see-through pages, and takes only the touches on its bar; YouTube's pages, player and mini player stay underneath.
// (Placed inside YouTube's bar, as the earlier attempt on wip/native-tab-bar was, the system never separated Search.)
//
// - Its tabs are YouTube's own, with YouTube's icons: YTPlus's tab bar items when YTPlus's bar is there (choosing one
//   chooses it on YTPlus's bar), else YouTube's visible tab buttons (YTPivotBarItemView; choosing one taps it). Read
//   at each layout of YouTube's bar; the system bar follows the selection.
// - YouTube's bar stays where it is, invisible, so YouTube's layout (page insets, the mini player) doesn't change; ours
//   hides and shows with it (YouTube's -[YTAppView hidePivotBar] / -showPivotBar, and the tab bar autohide).
// - The search tab never stays selected: it opens YouTube's search.
// - Every tab YTPlus shows is shown: iOS's limit (four beside the search circle, five without, then its own "More"
//   tab) is raised with -[UITabBarController _setMaximumNumberOfItems:], and the tabs narrow to fit. Should that ever
//   be refused, the tabs past iOS's limit are left out rather than put under "More".
// - Tapping the chosen tab again takes the page back to the top, and once there, back to the tab's first page.
// - Holding the first tab opens YouTube's settings, through YouTube's own command,
//   +[YTICommand applicationSettingsNavigationEndpoint].
// - The mini player fix (TabBarAutoHide.m) comes with it, under the same switch (Liquid Glass Tab Bar).
// - While YouTube's slim status bar is up at the bottom (YTPlus's sleep timer countdown), the bar is lifted (the
//   controller's additionalSafeAreaInsets) so its glass sits just above it, and the mini player follows. YouTube itself
//   only lifts its own bar, which is invisible here.
//
// The UITab API is newer than the SDK this builds with, so it's used through the runtime.
//
// Pure Objective-C runtime swizzling: no CydiaSubstrate / ElleKit dependency.

#import "Common.h"

NSString *const YTGSystemTabBarKey = @"YTGlass_SystemTabBar";

BOOL YTGSystemTabBarOn(void) {
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        on = YTGFeatureEnabled(YTGSystemTabBarKey) && NSClassFromString(@"UITab") != Nil && NSClassFromString(@"UISearchTab") != Nil;
    });
    return on;
}

static NSString *const STSearchIdentifier = @"ytglass.search";
static NSString *const STTabPrefix = @"ytglass.tab.";

static id STValue(id object, NSString *key) {
    @try { return [object valueForKey:key]; } @catch (__unused NSException *e) { return nil; }
}

static void STSend(id target, NSString *selectorName, id argument) {
    SEL selector = NSSelectorFromString(selectorName);
    if ([target respondsToSelector:selector]) ((void (*)(id, SEL, id))objc_msgSend)(target, selector, argument);
}

static void STOpenSettings(void) {
    Class commandClass = NSClassFromString(@"YTICommand");
    Class eventClass = NSClassFromString(@"YTCommandResponderEvent");
    SEL commandSel = NSSelectorFromString(@"applicationSettingsNavigationEndpoint");
    SEL eventSel = NSSelectorFromString(@"eventWithCommand:fromView:entry:sendClick:firstResponder:");
    if (![commandClass respondsToSelector:commandSel] || ![eventClass respondsToSelector:eventSel]) return;
    UIView *bar = TBHFindBar();
    SEL parentSel = NSSelectorFromString(@"parentResponder");
    id responder = nil;
    for (UIResponder *r = bar; r != nil && responder == nil; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class] && [r respondsToSelector:parentSel]) responder = r;
    }
    if (responder == nil) return;
    id command = ((id (*)(id, SEL))objc_msgSend)(commandClass, commandSel);
    id event = ((id (*)(id, SEL, id, UIView *, id, BOOL, id))objc_msgSend)(eventClass, eventSel, command, bar, nil, NO, responder);
    SEL send = NSSelectorFromString(@"send");
    if ([event respondsToSelector:send]) ((void (*)(id, SEL))objc_msgSend)(event, send);
}

#pragma mark - The host

// Over the whole of YouTube's app view, taking only the bar's touches (the search circle is part of the bar).
@interface STHost : UIView
@property (nonatomic, weak) UITabBarController *controller;
@end

@implementation STHost
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    UITabBar *tabBar = self.controller.tabBar;
    return hit && tabBar && !tabBar.hidden && [hit isDescendantOfView:tabBar] ? hit : nil;
}
@end

@interface STState : NSObject <UITabBarControllerDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, strong) UITabBarController *controller;
@property (nonatomic, strong) STHost *host;
@property (nonatomic, weak) UIView *bar;                   // YouTube's YTPivotBarView
@property (nonatomic, copy) NSString *signature;           // the tabs the controller was built with
@property (nonatomic, strong) NSPointerArray *items;       // YouTube's buttons, by tab index (weak), without YTPlus's bar
@property (nonatomic, weak) UITabBar *ytplusBar;           // YTPlus's bar, when the tabs are its items
@property (nonatomic, assign) BOOL syncing;                // selecting to match YouTube, not the user
@property (nonatomic, assign) CFTimeInterval heldUntil;    // the tap a hold ends in is no tab change
@end

static STState *STShared;

#pragma mark - YouTube's tabs

// iOS symbols, only for a tab whose YouTube icon can't be read.
static NSString *STSymbol(NSString *identifier) {
    NSDictionary *symbols = @{ @"FEwhat_to_watch": @"house", @"FEshorts": @"play.rectangle.on.rectangle", @"FEsubscriptions": @"play.square.stack",
                               @"FEhistory": @"clock.arrow.circlepath", @"FElibrary": @"person.crop.circle", @"FEyou": @"person.crop.circle",
                               @"FEdownloads": @"arrow.down.circle", @"FEexplore": @"safari" };
    return identifier ? symbols[identifier] : nil;
}

static UIImage *STImage(NSString *identifier, BOOL filled) {
    NSString *symbol = STSymbol(identifier) ?: @"circle";
    UIImage *image = filled ? [UIImage systemImageNamed:[symbol stringByAppendingString:@".fill"]] : nil;
    return image ?: [UIImage systemImageNamed:symbol];
}

// YTPlus's bar (a system UITabBar inside YouTube's), whose items carry YouTube's own icons, outline and filled.
static UITabBar *STYTPlusTabBar(UIView *bar) {
    for (UIView *subview in bar.subviews) if ([subview isKindOfClass:UITabBar.class]) return (UITabBar *)subview;
    return nil;
}

// Chooses a tab through YTPlus's bar, as a tap on it does.
static void STTapYTPlus(UITabBar *ytplus, NSUInteger index) {
    if (index >= ytplus.items.count) return;
    UITabBarItem *target = ytplus.items[index];
    if (ytplus.selectedItem == target) return;
    ytplus.selectedItem = target;
    id<UITabBarDelegate> delegate = ytplus.delegate;
    if ([delegate respondsToSelector:@selector(tabBar:didSelectItem:)]) [delegate tabBar:ytplus didSelectItem:target];
}

// Without YTPlus's bar: chooses a tab the way a tap on YouTube's button does.
static void STTapItem(UIView *item, NSUInteger index) {
    UIControl *button = STValue(item, @"navigationButton");
    id renderer = STValue(item, @"renderer"), delegate = STValue(item, @"delegate");
    SEL tap = NSSelectorFromString(@"didTapItemWithRenderer:");
    if ([button isKindOfClass:UIControl.class]) [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    else if (renderer && [delegate respondsToSelector:tap]) ((void (*)(id, SEL, id))objc_msgSend)(delegate, tap, renderer);
    __weak UIView *weakItem = item;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *again = weakItem, *bar = STShared.bar;
        if (again == nil || TBHTabSelected(again)) return;
        UITabBar *ytplus = STYTPlusTabBar(bar);
        if (index >= ytplus.items.count) return;
        UITabBarItem *target = ytplus.items[index];
        ytplus.selectedItem = target;
        id<UITabBarDelegate> ytplusDelegate = ytplus.delegate;
        if ([ytplusDelegate respondsToSelector:@selector(tabBar:didSelectItem:)]) [ytplusDelegate tabBar:ytplus didSelectItem:target];
    });
}

#pragma mark - The system tab bar

static UIViewController *STBlankPage(void) {
    UIViewController *page = [UIViewController new];
    page.view.backgroundColor = UIColor.clearColor;
    page.view.userInteractionEnabled = NO;
    return page;
}

static id STMakeTab(NSString *title, UIImage *image, UIImage *selectedImage, NSString *identifier) {
    Class tabClass = NSClassFromString(@"UITab");
    SEL init = NSSelectorFromString(@"initWithTitle:image:identifier:viewControllerProvider:");
    if (![tabClass instancesRespondToSelector:init]) return nil;
    UIViewController *(^provider)(id) = ^UIViewController *(__unused id tab) { return STBlankPage(); };
    id tab = ((id (*)(id, SEL, NSString *, UIImage *, NSString *, id))objc_msgSend)([tabClass alloc], init, title, image, identifier, provider);
    if (selectedImage) STSend(tab, @"setSelectedImage:", selectedImage); // iOS 26.1: filled while selected
    return tab;
}

static id STMakeSearchTab(void) {
    Class searchClass = NSClassFromString(@"UISearchTab");
    SEL init = NSSelectorFromString(@"initWithViewControllerProvider:");
    if (![searchClass instancesRespondToSelector:init]) return nil;
    UIViewController *(^provider)(id) = ^UIViewController *(__unused id tab) { return STBlankPage(); };
    id tab = ((id (*)(id, SEL, id))objc_msgSend)([searchClass alloc], init, provider);
    return tab;
}

static NSString *STTabIdentifier(id tab) {
    id identifier = STValue(tab, @"identifier");
    return [identifier isKindOfClass:NSString.class] ? identifier : nil;
}

static BOOL STIsSearchTab(id tab) {
    Class searchClass = NSClassFromString(@"UISearchTab");
    return (searchClass && [tab isKindOfClass:searchClass]) || [STTabIdentifier(tab) isEqualToString:STSearchIdentifier];
}

static void STSelectIndex(STState *state, NSUInteger index) {
    NSArray *tabs = STValue(state.controller, @"tabs");
    if (index >= tabs.count || STIsSearchTab(tabs[index])) return;
    id tab = tabs[index];
    if (STValue(state.controller, @"selectedTab") == tab) return;
    state.syncing = YES;
    STSend(state.controller, @"setSelectedTab:", tab);
    state.syncing = NO;
}

// The tab buttons the system draws, left to right.
static NSArray<UIView *> *STTabButtons(UITabBar *tabBar) {
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:tabBar];
    for (NSUInteger i = 0; i < queue.count && i < 400; i++) {
        UIView *view = queue[i];
        if (view != tabBar && [NSStringFromClass(view.class) containsString:@"TabButton"] && CGRectGetWidth(view.bounds) > 20.0) [buttons addObject:view];
        else [queue addObjectsFromArray:view.subviews];
    }
    [buttons sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        return [@([a convertPoint:CGPointZero toView:tabBar].x) compare:@([b convertPoint:CGPointZero toView:tabBar].x)];
    }];
    return buttons;
}

// A second tap on the chosen tab, as on iOS's own tab bars: back to the tab's first page when another page is open on
// top of it (a channel, search results), else that page back to the top.
static UIView *STAppView(UIView *bar);

// Back: YouTube's page stack (the YTScrollableNavigationController under YTAppView's controller) to its first page.
static BOOL STPopToRoot(UIView *bar) {
    UIView *appView = STAppView(bar);
    UIResponder *owner = appView.nextResponder;
    if (![owner isKindOfClass:UIViewController.class]) return NO;
    for (UIViewController *child in ((UIViewController *)owner).childViewControllers) {
        if (![child isKindOfClass:UINavigationController.class] || child.viewIfLoaded.window == nil) continue;
        UINavigationController *navigation = (UINavigationController *)child;
        if (navigation.viewControllers.count < 2) return NO;
        [navigation popToRootViewControllerAnimated:YES];
        return YES;
    }
    return NO;
}

// To the top, as a tap on the status bar does (YouTube's own bar doesn't, and neither do YTPlus's tabs). The page is
// the largest list on screen that scrolls up and down, outside the player.
// Where the last scroll to the top ended (Home's top sits a little below the list's own, HomeSpacing.m).
static __weak UIScrollView *STToppedView;
static CGFloat STToppedOffset;

// Takes the page's list back to the top; NO when it's there already.
static BOOL STScrollToTop(UIView *bar) {
    UIWindow *window = bar.window;
    if (window == nil) return NO;
    UIScrollView *best = nil;
    CGFloat bestArea = 0.0;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:window];
    for (NSUInteger i = 0; i < queue.count && i < 4000; i++) {
        UIView *view = queue[i];
        if (view.hidden || view.alpha < 0.01 || [NSStringFromClass(view.class) containsString:@"Player"]) continue;
        [queue addObjectsFromArray:view.subviews];
        if (![view isKindOfClass:UIScrollView.class]) continue;
        UIScrollView *scrollView = (UIScrollView *)view;
        if (scrollView.contentSize.height <= CGRectGetHeight(scrollView.bounds)) continue;
        CGRect onScreen = CGRectIntersection([scrollView convertRect:scrollView.bounds toView:window], window.bounds);
        CGFloat area = CGRectIsNull(onScreen) ? 0.0 : CGRectGetWidth(onScreen) * CGRectGetHeight(onScreen);
        if (area > bestArea) { best = scrollView; bestArea = area; }
    }
    if (best == nil) return NO;
    CGFloat offset = best.contentOffset.y;
    if (offset <= -best.adjustedContentInset.top + 1.0 || (best == STToppedView && fabs(offset - STToppedOffset) < 1.0)) return NO;
    SEL toTop = NSSelectorFromString(@"_scrollToTopIfPossible:");
    if ([best respondsToSelector:toTop]) ((void (*)(id, SEL, BOOL))objc_msgSend)(best, toTop, YES);
    else [best setContentOffset:CGPointMake(best.contentOffset.x, -best.adjustedContentInset.top) animated:YES];
    STToppedView = best;
    STToppedOffset = -best.adjustedContentInset.top;
    __weak UIScrollView *weakBest = best;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakBest != nil && weakBest == STToppedView) STToppedOffset = weakBest.contentOffset.y;
    });
    return YES;
}

@implementation STState

// Holding the first tab opens YouTube's settings: a little longer than iOS's own press, with a firm tap when it opens.
- (void)held:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) return;
    UITabBar *tabBar = self.controller.tabBar;
    UIView *first = STTabButtons(tabBar).firstObject;
    if (first == nil || !CGRectContainsPoint([first convertRect:first.bounds toView:tabBar], [hold locationInView:tabBar])) return;
    self.heldUntil = CACurrentMediaTime() + 2.0;
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    STOpenSettings();
}

// The tab buttons have recognizers of their own: the hold runs beside them.
- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(__unused UIGestureRecognizer *)b {
    return YES;
}

- (BOOL)tabBarController:(UITabBarController *)controller shouldSelectTab:(id)tab {
    if (self.syncing) return YES;
    if (CACurrentMediaTime() < self.heldUntil) return NO;
    if (STIsSearchTab(tab)) {
        YTGOpenSearch(self.bar ?: controller.view);
        return NO;
    }
    if (STValue(controller, @"selectedTab") == tab) {
        if (!STScrollToTop(self.bar)) STPopToRoot(self.bar);
        return NO;
    }
    NSUInteger index = [STValue(controller, @"tabs") indexOfObject:tab];
    UITabBar *ytplus = self.ytplusBar;
    if (ytplus) {
        STTapYTPlus(ytplus, index);
        return YES;
    }
    UIView *item = index < self.items.count ? (__bridge UIView *)[self.items pointerAtIndex:index] : nil;
    if (item && !TBHTabSelected(item)) STTapItem(item, index);
    return YES;
}

@end

// Room for every tab, not iOS's five (private: -[UITabBarController _setMaximumNumberOfItems:]).
static BOOL STRaiseLimit(UITabBarController *controller, NSUInteger slots) {
    SEL limit = NSSelectorFromString(@"_setMaximumNumberOfItems:");
    if (![controller respondsToSelector:limit]) return slots <= 5;
    @try {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(controller, limit, (NSInteger)MAX(slots, (NSUInteger)5));
    } @catch (__unused NSException *e) {
        return slots <= 5;
    }
    return YES;
}

// The image drawn as it is, not tinted; kept on the image so each pass hands back the same one.
static UIImage *STAsIs(UIImage *image) {
    static const void *key = &key;
    if (image.renderingMode == UIImageRenderingModeAlwaysOriginal) return image;
    UIImage *original = objc_getAssociatedObject(image, key);
    if (original == nil) {
        original = [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        objc_setAssociatedObject(image, key, original, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return original;
}

// YouTube's icon on its own button, for the selected and unselected look.
static UIImage *STButtonImage(UIView *item, BOOL selected) {
    UIButton *button = STValue(item, @"navigationButton");
    if (![button isKindOfClass:UIButton.class]) return nil;
    return [button imageForState:selected ? UIControlStateSelected : UIControlStateNormal] ?: button.currentImage;
}

// (Re)builds the tabs when YouTube's tabs or the search style change. They're YTPlus's items when its bar is there
// (YouTube's own tab buttons include hidden placeholders, and YTPlus may add or drop tabs), else YouTube's visible buttons.
static void STBuildTabs(STState *state, UIView *bar, NSArray<UIView *> *allItems) {
    UITabBar *ytplus = STYTPlusTabBar(bar);
    if (ytplus.items.count == 0) ytplus = nil;
    NSArray *titles = nil; // YouTube's names, read only when a tab has none of its own
    static BOOL iconsOnly; // YTPlus's "Remove tab labels"
    static dispatch_once_t once;
    dispatch_once(&once, ^{ iconsOnly = [[[NSUserDefaults alloc] initWithSuiteName:@"com.dvntm.ytlite"] boolForKey:@"removeLabels"]; });
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    for (UIView *item in allItems) if (!item.hidden && CGRectGetWidth(item.bounds) > 0.0) [items addObject:item];
    NSInteger mode = YTGSearchMode();
    NSMutableString *signature = [NSMutableString stringWithFormat:@"%ld|%@", (long)mode, ytplus ? @"ytplus" : @"youtube"];
    NSUInteger count = ytplus ? ytplus.items.count : items.count;
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<UIImage *> *images = [NSMutableArray array], *selectedImages = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) {
        NSString *title = nil;
        UIImage *image = nil, *selected = nil;
        if (ytplus) {
            UITabBarItem *item = ytplus.items[i];
            title = item.title;
            if (title.length == 0) {
                if (titles == nil) titles = TBHTabTitles(bar);
                id known = i < titles.count ? titles[i] : nil;
                title = [known isKindOfClass:NSString.class] ? known : nil;
            }
            // A picture rather than a glyph (the You tab's profile picture) is drawn as it is, the same for both looks:
            // tinted as a template it would be a plain disc.
            BOOL picture = item.image && item.image.renderingMode != UIImageRenderingModeAlwaysTemplate;
            image = picture ? STAsIs(item.image) : item.image;
            selected = picture ? image : item.selectedImage;
        } else {
            NSUInteger index = [allItems indexOfObject:items[i]];
            if (titles == nil) titles = TBHTabTitles(bar);
            id known = index < titles.count ? titles[index] : nil;
            title = [known isKindOfClass:NSString.class] ? known : nil;
            image = STButtonImage(items[i], NO) ?: STImage(TBHTabIdentifier(items[i]), NO);
            selected = STButtonImage(items[i], YES) ?: STImage(TBHTabIdentifier(items[i]), YES);
        }
        [names addObject:iconsOnly ? @"" : title ?: @""];
        [images addObject:image ?: STImage(nil, NO)];
        [selectedImages addObject:selected ?: images.lastObject];
        [signature appendFormat:@"|%@:%p:%p", names.lastObject, images.lastObject, selectedImages.lastObject];
    }
    if ([signature isEqualToString:state.signature]) return;
    if (!STRaiseLimit(state.controller, count + (mode == YTGSearchOff ? 0 : 1))) count = MIN(count, (NSUInteger)(mode == YTGSearchOff ? 5 : 4));
    // Built aside first: if a tab can't be made, the bar and what it maps to stay as they were.
    NSMutableArray *tabs = [NSMutableArray array];
    NSPointerArray *tabItems = [NSPointerArray weakObjectsPointerArray];
    for (NSUInteger i = 0; i < count; i++) {
        id tab = STMakeTab(names[i], images[i], selectedImages[i], [STTabPrefix stringByAppendingFormat:@"%lu", (unsigned long)i]);
        if (tab == nil) return;
        [tabs addObject:tab];
        if (!ytplus) [tabItems addPointer:(__bridge void *)items[i]];
    }
    state.items = tabItems;
    state.ytplusBar = ytplus;
    NSString *prominent = nil;
    if (mode == YTGSearchSeparate) {
        id search = STMakeSearchTab();
        if (search) [tabs addObject:search];
        prominent = STTabIdentifier(search);
    } else if (mode == YTGSearchInTabBar) {
        id search = STMakeTab(@"Search", [UIImage systemImageNamed:@"magnifyingglass"], nil, STSearchIdentifier);
        if (search) [tabs addObject:search];
    }
    state.syncing = YES;
    STSend(state.controller, @"setTabs:", tabs);
    // iOS 27: the prominent tab is drawn as its own glass circle beside the bar (the Music app's Search).
    STSend(state.controller, @"setProminentTabIdentifier:", prominent);
    state.syncing = NO;
    state.signature = signature;
}

// UIKit paints the controller's view and the views between it and the pages in the system background: all but the bar
// are made clear, and the pages' layer takes no touches.
static void STClearBackdrops(UITabBarController *controller) {
    UIView *root = controller.viewIfLoaded, *tabBar = controller.tabBar;
    if (root == nil) return;
    if (root.backgroundColor != UIColor.clearColor) root.backgroundColor = UIColor.clearColor;
    for (UIView *sub in root.subviews) {
        if (sub == tabBar || [tabBar isDescendantOfView:sub]) continue;
        NSString *name = NSStringFromClass(sub.class);
        if (![name containsString:@"Transition"] && ![name containsString:@"Wrapper"]) continue; // only the pages' layer
        if (sub.backgroundColor) sub.backgroundColor = UIColor.clearColor;
        if (sub.userInteractionEnabled) sub.userInteractionEnabled = NO;
        for (UIView *inner in sub.subviews) if (inner.backgroundColor) inner.backgroundColor = UIColor.clearColor;
    }
}

static STState *STMakeState(void) {
    STState *state = [STState new];
    UITabBarController *controller = [UITabBarController new];
    controller.delegate = state;
    controller.tabBar.tintColor = UIColor.labelColor; // the selected tab: white in dark mode, black in light
    state.controller = controller;
    STHost *host = [[STHost alloc] initWithFrame:CGRectZero];
    host.controller = controller;
    host.backgroundColor = UIColor.clearColor;
    state.host = host;
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:state action:@selector(held:)];
    hold.minimumPressDuration = 0.8;
    hold.delegate = state;
    hold.cancelsTouchesInView = NO;
    [controller.tabBar addGestureRecognizer:hold];
    return state;
}

#pragma mark - Following YouTube's bar

static UIView *STAppView(UIView *bar) {
    static Class appViewClass;
    if (appViewClass == Nil) appViewClass = NSClassFromString(@"YTAppView");
    for (UIView *view = bar.superview; view != nil; view = view.superview) if (appViewClass && [view isKindOfClass:appViewClass]) return view;
    return nil;
}

// Ours mirrors YouTube's bar: moved down by the same share of the way off the screen as YouTube's has gone. YouTube moves
// its bar inside its own animations, which our move joins, so the two can't drift apart. UIKit's own tab bar hiding
// stays out of it (a hide and a show animating over each other could leave the bar hidden for good).
static void STSync(STState *state) {
    UITabBarController *controller = state.controller;
    UIView *root = controller.viewIfLoaded, *bar = state.bar;
    UITabBar *tabBar = controller.tabBar;
    if (root == nil || bar == nil) return;
    SEL getter = NSSelectorFromString(@"isTabBarHidden"), setter = NSSelectorFromString(@"setTabBarHidden:animated:");
    if ([controller respondsToSelector:getter] && [controller respondsToSelector:setter] && ((BOOL (*)(id, SEL))objc_msgSend)(controller, getter)) {
        ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(controller, setter, NO, NO);
    }
    if (tabBar.hidden) tabBar.hidden = NO;
    if (tabBar.alpha < 0.01) tabBar.alpha = 1.0;
    CGFloat gone = 1.0;
    UIWindow *window = bar.window;
    if (window && !bar.hidden && bar.alpha >= 0.01) {
        CGRect frame = [bar convertRect:bar.bounds toView:nil];
        CGFloat height = MAX(1.0, CGRectGetHeight(frame)), shownTop = CGRectGetHeight(window.bounds) - height;
        gone = MIN(1.0, MAX(0.0, (CGRectGetMinY(frame) - shownTop) / height));
    }
    CGFloat travel = CGRectGetHeight(root.bounds) - CGRectGetMinY([tabBar convertRect:tabBar.bounds toView:root]) + 8.0;
    CGAffineTransform transform = CGAffineTransformMakeTranslation(0.0, round(gone * MAX(0.0, travel)));
    if (!CGAffineTransformEqualToTransform(root.transform, transform)) root.transform = transform;
}

// YouTube's own bar goes invisible (its background, its buttons and YTPlus's bar), staying in place for YouTube's layout.
static void STHideYouTubeBar(UIView *bar) {
    UIView *blur = STValue(bar, @"blurView");
    if ([blur isKindOfClass:UIView.class] && !blur.hidden) blur.hidden = YES;
    for (UIView *subview in bar.subviews) if (subview.alpha > 0.0) subview.alpha = 0.0;
    if (bar.backgroundColor != UIColor.clearColor) bar.backgroundColor = UIColor.clearColor;
}

static void STLayout(UIView *bar) {
    UIView *appView = STAppView(bar);
    NSArray<UIView *> *items = TBHTabItems(bar);
    if (appView == nil || bar.window == nil || items.count == 0) return;
    STState *state = STShared ?: (STShared = STMakeState());
    state.bar = bar;
    STHost *host = state.host;
    UITabBarController *controller = state.controller;
    if (host.superview != appView) {
        UIViewController *owner = nil;
        for (UIResponder *r = appView.nextResponder; r && owner == nil; r = r.nextResponder) {
            if ([r isKindOfClass:UIViewController.class]) owner = (UIViewController *)r;
        }
        [controller willMoveToParentViewController:nil];
        controller.viewIfLoaded.transform = CGAffineTransformIdentity;
        [controller.viewIfLoaded removeFromSuperview];
        [controller removeFromParentViewController];
        if (owner) [owner addChildViewController:controller];
        host.frame = appView.bounds;
        host.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        controller.view.frame = host.bounds;
        controller.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [host addSubview:controller.view];
        [appView addSubview:host];
        if (owner) [controller didMoveToParentViewController:owner];
    }
    // Just above YouTube's bar, so the player and the mini player (above it) stay above ours.
    UIView *barChild = bar;
    while (barChild.superview && barChild.superview != appView) barChild = barChild.superview;
    NSUInteger barIndex = [appView.subviews indexOfObject:barChild], hostIndex = [appView.subviews indexOfObject:host];
    if (barIndex != NSNotFound && hostIndex != barIndex + 1) [appView insertSubview:host aboveSubview:barChild];
    if (!CGRectEqualToRect(host.frame, appView.bounds)) host.frame = appView.bounds;
    STHideYouTubeBar(bar);
    STClearBackdrops(controller);
    STBuildTabs(state, bar, items);
    UITabBar *ytplus = state.ytplusBar;
    if (ytplus) {
        NSUInteger index = ytplus.selectedItem ? [ytplus.items indexOfObject:ytplus.selectedItem] : NSNotFound;
        if (index != NSNotFound) STSelectIndex(state, index);
    } else {
        for (NSUInteger i = 0; i < state.items.count; i++) {
            UIView *item = (__bridge UIView *)[state.items pointerAtIndex:i];
            if (item && TBHTabSelected(item)) STSelectIndex(state, i);
        }
    }
    STSync(state);
}

#pragma mark - YouTube's slim status bar

static NSHashTable<UIView *> *STSlimBars; // YTSlimStatusBarViews (YouTube keeps one for the app and one for the player)
static const CGFloat STSlimGap = 8.0;

CGFloat YTGSlimBarTop(void) {
    CGFloat top = NAN;
    for (UIView *slim in STSlimBars) {
        UIWindow *window = slim.window;
        if (window == nil || slim.hidden || slim.alpha < 0.01) continue;
        CGFloat y = CGRectGetMinY([slim convertRect:slim.bounds toView:nil]);
        if (y < CGRectGetHeight(window.bounds) - 1.0 && (isnan(top) || y < top)) top = y;
    }
    return top;
}

// The glass the system draws for the tabs (UIKit's _UITabBarItemPlatterView), else the bar itself.
static UIView *STGlass(UITabBar *tabBar) {
    for (UIView *subview in tabBar.subviews) {
        if ([NSStringFromClass(subview.class) containsString:@"PlatterView"] && CGRectGetWidth(subview.bounds) > 100.0) return subview;
    }
    return tabBar;
}

// Where the glass is when the bar is shown, unlifted (window points), kept from the last time it was on screen so it's
// known while the bar is hidden.
static CGFloat STGlassTop = NAN, STGlassBottom = NAN;

static void STRememberGlass(void) {
    UITabBarController *controller = STShared.controller;
    UITabBar *tabBar = controller.tabBar;
    SEL hiddenSel = NSSelectorFromString(@"isTabBarHidden");
    BOOL hidden = tabBar.hidden || controller.viewIfLoaded.transform.ty > 0.5 || ([controller respondsToSelector:hiddenSel] && ((BOOL (*)(id, SEL))objc_msgSend)(controller, hiddenSel));
    if (tabBar.window == nil || hidden) return;
    UIView *glass = STGlass(tabBar);
    CGRect frame = [glass convertRect:glass.bounds toView:nil];
    CGFloat lift = controller.additionalSafeAreaInsets.bottom;
    STGlassTop = CGRectGetMinY(frame) + lift;
    STGlassBottom = CGRectGetMaxY(frame) + lift;
}

CGFloat YTGTabBarGlassTop(void) {
    UITabBarController *controller = STShared.controller;
    if (controller.tabBar.window == nil) return NAN;
    STRememberGlass();
    return STGlassTop - controller.additionalSafeAreaInsets.bottom;
}

// Lifts the bar so its glass ends STSlimGap above the slim status bar, or lowers it back.
static void STFollowSlimBar(void) {
    STState *state = STShared;
    UITabBarController *controller = state.controller;
    UITabBar *tabBar = controller.tabBar;
    if (controller == nil || tabBar.window == nil) return;
    CGFloat lift = controller.additionalSafeAreaInsets.bottom, target = 0.0;
    CGFloat slimTop = YTGSlimBarTop();
    STRememberGlass();
    if (!isnan(slimTop) && !isnan(STGlassBottom)) target = MAX(0.0, ceil(STGlassBottom - (slimTop - STSlimGap)));
    if (fabs(target - lift) < 0.5) return;
    [UIView animateWithDuration:0.25 animations:^{
        controller.additionalSafeAreaInsets = UIEdgeInsetsMake(0.0, 0.0, target, 0.0);
        [controller.view layoutIfNeeded];
    }];
    TBHMiniReposition();
}

// The slim status bar slides up from the bottom and back down, then hides: followed once per change.
static void STSlimChanged(UIView *slim) {
    if (STSlimBars == nil) STSlimBars = [NSHashTable weakObjectsHashTable];
    [STSlimBars addObject:slim];
    static BOOL pending;
    if (pending) return;
    pending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        pending = NO;
        STFollowSlimBar();
    });
}

static IMP OriginalSlimSetFrame, OriginalSlimSetCenter, OriginalSlimSetHidden;

static void STSlimSetFrame(UIView *self, SEL _cmd, CGRect frame) {
    ((void (*)(id, SEL, CGRect))OriginalSlimSetFrame)(self, _cmd, frame);
    STSlimChanged(self);
}

static void STSlimSetCenter(UIView *self, SEL _cmd, CGPoint center) {
    ((void (*)(id, SEL, CGPoint))OriginalSlimSetCenter)(self, _cmd, center);
    STSlimChanged(self);
}

static void STSlimSetHidden(UIView *self, SEL _cmd, BOOL hidden) {
    ((void (*)(id, SEL, BOOL))OriginalSlimSetHidden)(self, _cmd, hidden);
    STSlimChanged(self);
}

#pragma mark - Hooks

static IMP OriginalBarLayout, OriginalItemSetSelected, OriginalHidePivotBar, OriginalShowPivotBar, OriginalTabBarSetSelected;

// YTPlus's bar changed its selection (YouTube switched tabs): the system bar follows.
static void STTabBarSetSelected(UITabBar *self, SEL _cmd, UITabBarItem *item) {
    ((void (*)(id, SEL, UITabBarItem *))OriginalTabBarSetSelected)(self, _cmd, item);
    STState *state = STShared;
    if (state == nil || state.ytplusBar != self || item == nil) return;
    NSUInteger index = [self.items indexOfObject:item];
    if (index != NSNotFound) STSelectIndex(state, index);
}

static void STBarLayout(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))OriginalBarLayout)(self, _cmd);
    STLayout(self);
}

// YouTube changed the selection (a tab opened from elsewhere, or at launch): the system bar follows.
static void STItemSetSelected(UIView *self, SEL _cmd, BOOL selected) {
    ((void (*)(id, SEL, BOOL))OriginalItemSetSelected)(self, _cmd, selected);
    STState *state = STShared;
    if (!selected || state == nil || state.ytplusBar) return;
    for (NSUInteger i = 0; i < state.items.count; i++) {
        if ([state.items pointerAtIndex:i] == (__bridge void *)self) STSelectIndex(state, i);
    }
}

// YouTube moves its bar off the screen and back without laying it out (when the player opens and closes): ours follows
// where it is.
static IMP OriginalBarSetFrame, OriginalBarSetCenter, OriginalBarSetHidden, OriginalBarSetAlpha;

static void STFollowBar(UIView *bar) {
    STState *state = STShared;
    if (state == nil || state.bar != bar) return;
    STSync(state);
}

static void STBarSetFrame(UIView *self, SEL _cmd, CGRect frame) {
    ((void (*)(id, SEL, CGRect))OriginalBarSetFrame)(self, _cmd, frame);
    STFollowBar(self);
}

static void STBarSetCenter(UIView *self, SEL _cmd, CGPoint center) {
    ((void (*)(id, SEL, CGPoint))OriginalBarSetCenter)(self, _cmd, center);
    STFollowBar(self);
}

static void STBarSetHidden(UIView *self, SEL _cmd, BOOL hidden) {
    ((void (*)(id, SEL, BOOL))OriginalBarSetHidden)(self, _cmd, hidden);
    STFollowBar(self);
}

static void STBarSetAlpha(UIView *self, SEL _cmd, CGFloat alpha) {
    ((void (*)(id, SEL, CGFloat))OriginalBarSetAlpha)(self, _cmd, alpha);
    STFollowBar(self);
}

// YouTube hides or shows its bar (on scroll, for the player, or the tab bar autohide): ours goes with it.
static void STHidePivotBar(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))OriginalHidePivotBar)(self, _cmd);
    if (STShared) STSync(STShared);
}

static void STShowPivotBar(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))OriginalShowPivotBar)(self, _cmd);
    if (STShared) STSync(STShared);
}

__attribute__((constructor)) static void STInit(void) {
    if (!YTGSystemTabBarOn()) return;
    @autoreleasepool {
        Class pivotBar = NSClassFromString(@"YTPivotBarView");
        TBHHookMethod(pivotBar, @"layoutSubviews", (IMP)STBarLayout, &OriginalBarLayout);
        TBHHookMethod(pivotBar, @"setFrame:", (IMP)STBarSetFrame, &OriginalBarSetFrame);
        TBHHookMethod(pivotBar, @"setCenter:", (IMP)STBarSetCenter, &OriginalBarSetCenter);
        TBHHookMethod(pivotBar, @"setHidden:", (IMP)STBarSetHidden, &OriginalBarSetHidden);
        TBHHookMethod(pivotBar, @"setAlpha:", (IMP)STBarSetAlpha, &OriginalBarSetAlpha);
        TBHHookMethod(NSClassFromString(@"YTPivotBarItemView"), @"setSelected:", (IMP)STItemSetSelected, &OriginalItemSetSelected);
        TBHHookMethod(UITabBar.class, @"setSelectedItem:", (IMP)STTabBarSetSelected, &OriginalTabBarSetSelected);
        Class appView = NSClassFromString(@"YTAppView");
        TBHHookMethod(appView, @"hidePivotBar", (IMP)STHidePivotBar, &OriginalHidePivotBar);
        TBHHookMethod(appView, @"showPivotBar", (IMP)STShowPivotBar, &OriginalShowPivotBar);
        Class slim = NSClassFromString(@"YTSlimStatusBarView");
        TBHHookMethod(slim, @"setFrame:", (IMP)STSlimSetFrame, &OriginalSlimSetFrame);
        TBHHookMethod(slim, @"setCenter:", (IMP)STSlimSetCenter, &OriginalSlimSetCenter);
        TBHHookMethod(slim, @"setHidden:", (IMP)STSlimSetHidden, &OriginalSlimSetHidden);
    }
}

// TabBarAutoHide
// Hides YouTube's tab bar when you scroll down, on every page (YouTube itself only
// does this on Home). Meant as an add-on for builds that already restyle the tab bar,
// such as YTPlus with its Liquid Glass tab bar.
//
// The scroll tracking is ported from YTKACE (https://github.com/itzzace/ytkace) v1.1.1,
// TabBarHooks.mm. MIT License, Copyright (c) 2026 YTKACE contributors. See LICENSE.
//
// How it hides the bar:
// - It calls YouTube's own -[YTAppView hidePivotBar] / -showPivotBar, the same calls YouTube
//   makes on Home. YTAppView lays the bar out by frame on every layout pass, so moving the bar
//   any other way (e.g. with a transform) gets undone straight away; going through YouTube
//   keeps the layout, the feed's bottom inset and the mini-player in step.
// - With YTPlus, the visible glass bar is a system UITabBar laid out inside YouTube's
//   YTPivotBarView, so it moves with it.
// - Never on Shorts. It adds no views and changes nothing about how the bar looks.
//
// Pure Objective-C runtime swizzling: no CydiaSubstrate / ElleKit dependency.

#import "Common.h"

#pragma mark - Tab bar helpers

static const void *TBHSelectedKey = &TBHSelectedKey;
static __weak UIView *TBHBar;      // the YTPivotBarView currently on screen
static __weak UIView *TBHLastSelected; // the tab button selected last (kept up to date by TBHItemSetSelected)

static Class TBHItemClass(void) {
    static Class itemClass;
    if (itemClass == Nil) itemClass = NSClassFromString(@"YTPivotBarItemView");
    return itemClass;
}

static void TBHCollectItems(UIView *view, NSMutableArray<UIView *> *items) {
    if (TBHItemClass() && [view isKindOfClass:TBHItemClass()]) {
        [items addObject:view];
        return;
    }
    for (UIView *subview in view.subviews) TBHCollectItems(subview, items);
}

static BOOL TBHItemSelected(UIView *item) {
    if ([objc_getAssociatedObject(item, TBHSelectedKey) boolValue]) return YES;
    if ([item respondsToSelector:@selector(isSelected)] && ((BOOL (*)(id, SEL))objc_msgSend)(item, @selector(isSelected))) return YES;
    return (item.accessibilityTraits & UIAccessibilityTraitSelected) != 0;
}

static UIView *TBHSelectedItem(UIView *bar) {
    UIView *last = TBHLastSelected;
    if (last != nil && TBHItemSelected(last) && [last isDescendantOfView:bar]) return last;
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    TBHCollectItems(bar, items);
    // Hidden buttons count too: tweaks like YTPlus hide YouTube's own buttons behind a system
    // UITabBar, but YouTube still keeps their selected state up to date.
    for (UIView *item in items) {
        if (TBHItemSelected(item)) return (TBHLastSelected = item);
    }
    return nil;
}

static NSString *TBHItemIdentifier(UIView *item) {
    id renderer = nil, identifier = nil;
    @try { renderer = [item valueForKey:@"renderer"]; } @catch (__unused NSException *e) {}
    @try { identifier = [renderer valueForKey:@"pivotIdentifier"]; } @catch (__unused NSException *e) {}
    if ([identifier isKindOfClass:NSString.class] && [identifier length]) return identifier;
    // YouTube 21.43.5's Home button has no renderer at all: it's the first button in the bar.
    if (renderer != nil) return nil;
    UIView *bar = item.superview;
    while (bar != nil && ![NSStringFromClass(bar.class) isEqualToString:@"YTPivotBarView"]) bar = bar.superview;
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    if (bar) TBHCollectItems(bar, items);
    return items.firstObject == item ? @"FEwhat_to_watch" : nil;
}

// Whether the tab bar has a Shorts tab (YTPlus can remove it). Decided once every tab's identifier can be read;
// selecting a Shorts tab later turns it back on (TBHItemSetSelected).
typedef NS_ENUM(NSInteger, TBHShortsTabState) { TBHShortsTabUnknown, TBHShortsTabNone, TBHShortsTabPresent };
static TBHShortsTabState TBHShortsTab;

static BOOL TBHHasShortsTab(UIView *bar) {
    if (TBHShortsTab != TBHShortsTabUnknown) return TBHShortsTab == TBHShortsTabPresent;
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    TBHCollectItems(bar, items);
    if (items.count == 0) return YES;
    for (UIView *item in items) {
        NSString *identifier = TBHItemIdentifier(item);
        if (identifier == nil) return YES; // not readable yet
        if ([identifier isEqualToString:@"FEshorts"]) {
            TBHShortsTab = TBHShortsTabPresent;
            return YES;
        }
    }
    TBHShortsTab = TBHShortsTabNone;
    return NO;
}

static BOOL TBHOnShorts(UIView *bar) {
    if (!TBHHasShortsTab(bar)) return NO;
    UIView *selected = TBHSelectedItem(bar);
    return selected != nil && [TBHItemIdentifier(selected) isEqualToString:@"FEshorts"];
}

// YTAppView owns the bar's position; hiding through it is what YouTube does on Home.
// Asked on every scroll step, so the last answer is kept while the bar stays inside it.
static UIView *TBHAppView(UIView *bar) {
    static Class appViewClass;
    static __weak UIView *lastBar, *lastAppView;
    if (bar == lastBar && lastAppView != nil && bar.window == lastAppView.window) return lastAppView;
    if (appViewClass == Nil) appViewClass = NSClassFromString(@"YTAppView");
    if (appViewClass == Nil) return nil;
    for (UIView *view = bar.superview; view != nil; view = view.superview) {
        if ([view isKindOfClass:appViewClass]) {
            lastBar = bar;
            lastAppView = view;
            return view;
        }
    }
    return nil;
}

static void TBHAppViewCall(UIView *appView, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (appView != nil && [appView respondsToSelector:selector]) ((void (*)(id, SEL))objc_msgSend)(appView, selector);
}

static BOOL TBHBarHidden(UIView *bar) {
    UIView *appView = bar ? TBHAppView(bar) : nil;
    static SEL selector;
    if (selector == NULL) selector = NSSelectorFromString(@"isPivotBarHidden");
    if (appView == nil || ![appView respondsToSelector:selector]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(appView, selector);
}

#pragma mark - Hide / show

static CGFloat TBHProgress; // 0 = fully shown, 1 = scrolled far enough to hide

static void TBHSetBarHidden(UIView *bar, BOOL hidden) {
    if (bar == nil || TBHBarHidden(bar) == hidden) return;
    if (hidden && (TBHOnShorts(bar) || bar.hidden || bar.alpha < 0.01 || bar.window == nil)) return;
    TBHProgress = hidden ? 1.0 : 0.0;
    TBHAppViewCall(TBHAppView(bar), hidden ? @"hidePivotBar" : @"showPivotBar");
}

#pragma mark - The mini player docks above the bar

// The floating mini player, docked at the bottom, sits 8pt above what's below it: the system tab bar's glass while the
// bar is shown, the home indicator area while it's hidden, and YouTube's slim status bar (YTPlus's sleep timer
// countdown) while that's up. YouTube lays the mini player out again often (every countdown update, its own docking
// after a drag, its own hiding of the bar on Home), so the place is applied to the frame and center YouTube sets, and
// set again (animated, with the bar) when the bar hides or shows or the slim bar comes and goes. Not while it's being
// dragged, nor once it's dragged up away from the bottom, nor while it grows into the player.
static __weak UIView *TBHMini; // the mini player, recorded as it appears and moves (YTWatchFloating... hooks)
static const CGFloat TBHMiniGap = 8.0;

// The animation YouTube just added to the bar's position (on the bar or the view it moves), if any.
static CAAnimation *TBHBarAnimation(UIView *bar) {
    for (UIView *view = bar; view != nil && ![NSStringFromClass(view.class) isEqualToString:@"YTAppView"]; view = view.superview) {
        for (NSString *key in view.layer.animationKeys) {
            if ([key rangeOfString:@"position"].location == NSNotFound && [key rangeOfString:@"bounds"].location == NSNotFound &&
                [key rangeOfString:@"transform"].location == NSNotFound) continue;
            CAAnimation *animation = [view.layer animationForKey:key];
            if (animation) return animation;
        }
    }
    return nil;
}

// Where the docked mini player's bottom goes, in window points.
static CGFloat TBHDockBottom(UIWindow *window, BOOL barHidden) {
    CGFloat height = CGRectGetHeight(window.bounds), below = height - window.safeAreaInsets.bottom;
    if (!barHidden) {
        CGFloat glassTop = YTGTabBarGlassTop();
        below = isnan(glassTop) ? height - CGRectGetHeight(TBHBar.bounds) : glassTop;
    }
    CGFloat slimTop = YTGSlimBarTop();
    if (!isnan(slimTop)) below = MIN(below, slimTop);
    return below - TBHMiniGap;
}

// The finger is on it (YouTube's pan on it or a view holding it).
static BOOL TBHMiniDragged(UIView *mini) {
    for (UIView *view = mini; view != nil && view != mini.window; view = view.superview) {
        for (UIGestureRecognizer *recognizer in view.gestureRecognizers) {
            if (![recognizer isKindOfClass:UIPanGestureRecognizer.class]) continue;
            if (recognizer.state == UIGestureRecognizerStateBegan || recognizer.state == UIGestureRecognizerStateChanged) return YES;
        }
    }
    return NO;
}

// How far a mini player frame (window points) moves to dock; 0 when it isn't docked at the bottom or is being dragged.
static CGFloat TBHDockOffset(UIView *mini, CGRect frame) {
    UIWindow *window = mini.window;
    UIView *bar = TBHBar;
    if (window == nil || bar == nil || CGRectGetHeight(frame) > 200.0) return 0.0; // growing into the player
    if (CGRectGetMaxY(frame) < CGRectGetHeight(window.bounds) * 0.6 || TBHMiniDragged(mini)) return 0.0;
    return TBHDockBottom(window, TBHBarHidden(bar)) - CGRectGetMaxY(frame);
}

static IMP OriginalMiniSetCenter, OriginalMiniSetFrame, OriginalMiniDidMoveToWindow;

// Docked again where it is now, with the bar's own animation (its duration and curve) when the bar is moving.
static void TBHDockMini(UIView *mini, BOOL withBar) {
    if (mini.window == nil) return;
    CGFloat offset = TBHDockOffset(mini, [mini.superview convertRect:mini.frame toView:nil]);
    if (fabs(offset) < 0.5) return;
    CGPoint center = mini.center;
    center.y += offset;
    CAAnimation *barAnimation = withBar ? TBHBarAnimation(TBHBar) : nil;
    NSTimeInterval duration = barAnimation.duration > 0.0 ? barAnimation.duration : 0.25;
    [UIView animateWithDuration:duration delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        ((void (*)(id, SEL, CGPoint))OriginalMiniSetCenter)(mini, @selector(setCenter:), center);
    } completion:nil];
}

static IMP OriginalHidePivotBar, OriginalShowPivotBar;

static void TBHHidePivotBar(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))OriginalHidePivotBar)(self, _cmd);
    if (TBHMini.window == self.window) TBHDockMini(TBHMini, YES);
}

static void TBHShowPivotBar(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))OriginalShowPivotBar)(self, _cmd);
    if (TBHMini.window == self.window) TBHDockMini(TBHMini, YES);
}

static void TBHMiniSetCenter(UIView *self, SEL _cmd, CGPoint center) {
    TBHMini = self;
    CGSize size = self.bounds.size;
    CGRect frame = CGRectMake(center.x - size.width / 2.0, center.y - size.height / 2.0, size.width, size.height);
    if (self.superview) center.y += TBHDockOffset(self, [self.superview convertRect:frame toView:nil]);
    ((void (*)(id, SEL, CGPoint))OriginalMiniSetCenter)(self, _cmd, center);
}

static void TBHMiniSetFrame(UIView *self, SEL _cmd, CGRect frame) {
    TBHMini = self;
    if (self.superview) frame.origin.y += TBHDockOffset(self, [self.superview convertRect:frame toView:nil]);
    ((void (*)(id, SEL, CGRect))OriginalMiniSetFrame)(self, _cmd, frame);
}

static void TBHMiniDidMoveToWindow(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))OriginalMiniDidMoveToWindow)(self, _cmd);
    if (self.window) {
        TBHMini = self;
        TBHDockMini(self, NO);
    }
}

#pragma mark - Scroll tracking (from YTKACE)

// The scroll offset at the end of the list (past it, the list is bouncing back or loading more).
static CGFloat TBHListEnd(UIScrollView *scrollView) {
    return scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - CGRectGetHeight(scrollView.bounds);
}

static CGFloat const TBHDistance = 64.0; // points of scrolling down before the bar hides
static __weak UIScrollView *TBHScroll;      // the feed currently being followed
static CFTimeInterval TBHLastTouchTime;     // last time any scroll view was dragged or flinging
static CGFloat TBHLastOffset;
static const void *TBHPanKey = &TBHPanKey;

// A list inside the video page (the player and the list under it). Its scrolling must never move the tab bar: YouTube's
// bar sits above the video page, so showing it there put the bar over the player. Decided once per list.
static const void *TBHInPlayerKey = &TBHInPlayerKey;

static BOOL TBHInPlayer(UIScrollView *scrollView) {
    NSNumber *known = objc_getAssociatedObject(scrollView, TBHInPlayerKey);
    if (known) return known.boolValue;
    static Class watchLayer;
    if (watchLayer == Nil) watchLayer = NSClassFromString(@"YTWatchLayerView");
    BOOL inPlayer = NO;
    for (UIView *v = scrollView.superview; v != nil && !inPlayer; v = v.superview) {
        inPlayer = watchLayer ? [v isKindOfClass:watchLayer] : [NSStringFromClass(v.class) hasPrefix:@"YTWatch"];
    }
    objc_setAssociatedObject(scrollView, TBHInPlayerKey, @(inPlayer), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return inPlayer;
}

static BOOL TBHEligible(UIScrollView *scrollView, UIView *bar) {
    UIWindow *window = bar.window;
    if (window == nil || scrollView.window != window) return NO;
    if (TBHInPlayer(scrollView)) return NO;
    // Only the page's main feed, not small horizontal shelves or sheets.
    if (CGRectGetHeight(scrollView.bounds) < CGRectGetHeight(window.bounds) * 0.4) return NO;
    // Shorts (and other one-item-per-page pagers) never hide the bar, even if the tab can't be read.
    if (scrollView.pagingEnabled) return NO;
    CGFloat range = scrollView.contentSize.height + scrollView.adjustedContentInset.top +
        scrollView.adjustedContentInset.bottom - CGRectGetHeight(scrollView.bounds);
    if (range < TBHDistance * 1.5) return NO;
    return !TBHOnShorts(bar);
}

@interface TBHPanTracker : NSObject
@end

@implementation TBHPanTracker

// Decides at finger-lift, projecting a fling forward the way UIScrollView will.
- (void)pan:(UIPanGestureRecognizer *)pan {
    UIScrollView *scrollView = (UIScrollView *)pan.view;
    UIView *bar = TBHBar;
    if (bar == nil || ![scrollView isKindOfClass:UIScrollView.class]) return;
    if (pan.state == UIGestureRecognizerStateBegan) {
        if (!TBHEligible(scrollView, bar)) return;
        TBHScroll = scrollView;
        TBHLastOffset = scrollView.contentOffset.y;
        return;
    }
    if (pan.state != UIGestureRecognizerStateEnded && pan.state != UIGestureRecognizerStateCancelled &&
        pan.state != UIGestureRecognizerStateFailed) return;
    if (TBHScroll != scrollView) return;
    BOOL hidden = TBHBarHidden(bar);
    CGFloat progress = TBHProgress;
    CGFloat velocity = -[pan velocityInView:scrollView].y;
    if (scrollView.contentOffset.y >= TBHListEnd(scrollView) - 0.5) return; // let go past the end of the list: leave the bar as it is
    if (pan.state == UIGestureRecognizerStateEnded && fabs(velocity) > 50.0) {
        CGFloat rate = scrollView.decelerationRate;
        CGFloat travel = velocity / 1000.0 * rate / MAX(0.0001, 1.0 - rate);
        CGFloat minY = -scrollView.adjustedContentInset.top;
        CGFloat maxY = MAX(minY, scrollView.contentSize.height + scrollView.adjustedContentInset.bottom -
                                 CGRectGetHeight(scrollView.bounds));
        CGFloat target = MAX(minY, MIN(maxY, scrollView.contentOffset.y + travel));
        progress += (target - scrollView.contentOffset.y) / TBHDistance;
        if (target <= minY + 0.5) progress = 0.0;
    }
    if (progress >= 1.0) {
        if (hidden) TBHProgress = 1.0;
        else TBHSetBarHidden(bar, YES);
    } else if (hidden) {
        TBHSetBarHidden(bar, NO);
    } else {
        TBHProgress = 0.0;
    }
}

@end

static IMP OriginalScrollSetContentOffset;

static void TBHScrollSetContentOffset(UIScrollView *receiver, SEL selector, CGPoint offset) {
    if (THBHoldsOffset(receiver)) return; // YouTube scrolling the feed back to the top mid-scroll (HideTopBar.m)
    ((void (*)(id, SEL, CGPoint))OriginalScrollSetContentOffset)(receiver, selector, offset);
    UIView *bar = TBHBar;
    if (bar == nil) return;
    // Is this movement caused by the user? Directly (being dragged or flinging), or indirectly:
    // some pages (e.g. History, with its collapsing header) nest two scroll views, where the
    // finger drives an outer one that only moves the header and code moves the inner list.
    CFTimeInterval now = CACurrentMediaTime();
    BOOL touching = receiver.isTracking || receiver.isDecelerating;
    if (touching) TBHLastTouchTime = now;
    BOOL userDriven = touching || now - TBHLastTouchTime < 0.25;
    // First time the user drags this scroll view: also follow its pan gesture (fling projection).
    if (receiver.isTracking && objc_getAssociatedObject(receiver, TBHPanKey) == nil) {
        static TBHPanTracker *tracker;
        if (tracker == nil) tracker = [TBHPanTracker new];
        objc_setAssociatedObject(receiver, TBHPanKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [receiver.panGestureRecognizer addTarget:tracker action:@selector(pan:)];
    }
    CGFloat y = receiver.contentOffset.y;
    if (receiver != TBHScroll) {
        // Follow the page's main feed: the first tall, long scroll view the user moves.
        if (!userDriven || !TBHEligible(receiver, bar)) return;
        TBHScroll = receiver;
        TBHLastOffset = y;
        return;
    }
    BOOL hidden = TBHBarHidden(bar);
    static BOOL lastHidden;
    if (hidden != lastHidden) { // changed by YouTube itself (Home, tab switch, navigation)
        lastHidden = hidden;
        TBHProgress = hidden ? 1.0 : 0.0;
    }
    if (y <= -receiver.adjustedContentInset.top + 0.5) { // back at the top
        TBHLastOffset = y;
        if (hidden) TBHSetBarHidden(bar, NO);
        else TBHProgress = 0.0;
        return;
    }
    if (!userDriven) { // YouTube moving the feed by itself (restoring a position etc.)
        TBHLastOffset = y;
        return;
    }
    // Past the end of the list (it bounces back, or new videos are still loading in): not a scroll up.
    CGFloat end = TBHListEnd(receiver);
    if (y >= end - 0.5 || TBHLastOffset >= end - 0.5) {
        TBHLastOffset = y;
        return;
    }
    CGFloat delta = y - TBHLastOffset;
    TBHLastOffset = y;
    if (fabs(delta) < 0.01) return;
    CGFloat progress = MAX(hidden ? 0.01 : 0.0, MIN(1.0, TBHProgress + delta / TBHDistance));
    if (!hidden && progress >= 1.0) {
        TBHSetBarHidden(bar, YES);
        return;
    }
    // Bring the bar back as soon as the user scrolls up a little (about 25pt).
    if (hidden && progress <= 0.6) {
        TBHSetBarHidden(bar, NO);
        return;
    }
    TBHProgress = progress;
}

#pragma mark - Tab bar hooks

static IMP OriginalBarLayout;
static IMP OriginalItemSetSelected;

static void TBHBarLayout(UIView *self, SEL _cmd) {
    if (OriginalBarLayout) ((void (*)(id, SEL))OriginalBarLayout)(self, _cmd);
    TBHBar = self;
    if (TBHBarHidden(self) && TBHOnShorts(self)) TBHSetBarHidden(self, NO); // never hidden on Shorts
}

static void TBHItemSetSelected(UIView *self, SEL _cmd, BOOL selected) {
    BOOL wasSelected = [objc_getAssociatedObject(self, TBHSelectedKey) boolValue];
    if (OriginalItemSetSelected) ((void (*)(id, SEL, BOOL))OriginalItemSetSelected)(self, _cmd, selected);
    objc_setAssociatedObject(self, TBHSelectedKey, @(selected), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!selected) return;
    TBHLastSelected = self;
    if (TBHShortsTab == TBHShortsTabNone && [TBHItemIdentifier(self) isEqualToString:@"FEshorts"]) TBHShortsTab = TBHShortsTabPresent;
    if (wasSelected) return;
    UIView *bar = self.superview;
    while (bar != nil && ![NSStringFromClass(bar.class) isEqualToString:@"YTPivotBarView"]) bar = bar.superview;
    TBHSetBarHidden(bar, NO); // switching tabs always brings the bar back
}

__attribute__((constructor)) static void TBHInit(void) {
    @autoreleasepool {
        TBHHookMethod(NSClassFromString(@"YTPivotBarView"), @"layoutSubviews", (IMP)TBHBarLayout, &OriginalBarLayout);
        TBHHookMethod(NSClassFromString(@"YTPivotBarItemView"), @"setSelected:", (IMP)TBHItemSetSelected, &OriginalItemSetSelected);
        // Only YouTube's lists (Home, Subscriptions, History and the other feeds), not every scroll view in the app.
        TBHHookMethod(NSClassFromString(@"YTAsyncCollectionView"), @"setContentOffset:", (IMP)TBHScrollSetContentOffset, &OriginalScrollSetContentOffset);
        if (!YTGSystemTabBarOn()) return; // the mini player fix comes with the Liquid Glass Tab Bar
        Class appView = NSClassFromString(@"YTAppView");
        TBHHookMethod(appView, @"hidePivotBar", (IMP)TBHHidePivotBar, &OriginalHidePivotBar);
        TBHHookMethod(appView, @"showPivotBar", (IMP)TBHShowPivotBar, &OriginalShowPivotBar);
        Class mini = NSClassFromString(@"YTWatchFloatingMiniplayerWithPersistentControlsView");
        TBHHookMethod(mini, @"setCenter:", (IMP)TBHMiniSetCenter, &OriginalMiniSetCenter);
        TBHHookMethod(mini, @"setFrame:", (IMP)TBHMiniSetFrame, &OriginalMiniSetFrame);
        TBHHookMethod(mini, @"didMoveToWindow", (IMP)TBHMiniDidMoveToWindow, &OriginalMiniDidMoveToWindow);
    }
}

// The system tab bar moved (the slim bar came or went): docked again above it.
void TBHMiniReposition(void) {
    TBHDockMini(TBHMini, NO);
}

UIView *TBHFindBar(void) {
    UIView *bar = TBHBar;
    if (bar) return bar;
    Class cls = NSClassFromString(@"YTPivotBarView");
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
    }
    for (UIWindow *window in windows) {
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:window];
        for (NSUInteger i = 0; i < queue.count && i < 2000 && bar == nil; i++) {
            if (cls && [queue[i] isKindOfClass:cls]) bar = queue[i];
            else [queue addObjectsFromArray:queue[i].subviews];
        }
        if (bar) break;
    }
    return bar;
}

NSString *TBHPageIdentifier(UIResponder *from) {
    static SEL endpointSel;
    if (endpointSel == NULL) endpointSel = NSSelectorFromString(@"navigationEndpoint");
    UIViewController *page = nil;
    for (UIResponder *r = from; r != nil && page == nil; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) page = (UIViewController *)r;
    }
    for (UIViewController *v = page; v != nil; v = v.parentViewController) {
        if (![v respondsToSelector:endpointSel]) continue;
        id endpoint = ((id (*)(id, SEL))objc_msgSend)(v, endpointSel), browseId = nil;
        @try { browseId = [endpoint valueForKeyPath:@"browseEndpoint.browseId"]; } @catch (__unused NSException *e) {}
        if ([browseId isKindOfClass:NSString.class] && [browseId length]) return browseId;
    }
    return nil;
}

NSString *TBHSelectedTabIdentifier(void) {
    UIView *bar = TBHFindBar();
    UIView *selected = bar ? TBHSelectedItem(bar) : nil;
    return selected ? TBHItemIdentifier(selected) : nil;
}

// A tab's label as YouTube shows it (in the app's language).
static NSString *TBHItemTitle(UIView *item) {
    id renderer = nil, title = nil;
    @try { renderer = [item valueForKey:@"renderer"]; } @catch (__unused NSException *e) {}
    @try { title = [renderer valueForKey:@"title"]; } @catch (__unused NSException *e) {}
    SEL plain = NSSelectorFromString(@"stringWithFormattingRemoved");
    if (title && ![title isKindOfClass:NSString.class] && [title respondsToSelector:plain]) {
        title = ((id (*)(id, SEL))objc_msgSend)(title, plain);
    }
    if ([title isKindOfClass:NSString.class] && [title length]) return title;
    NSString *label = item.accessibilityLabel;
    return label.length ? label : nil;
}

NSArray<UIView *> *TBHTabItems(UIView *bar) {
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    if (bar) TBHCollectItems(bar, items);
    return items;
}

NSString *TBHTabIdentifier(UIView *item) {
    return TBHItemIdentifier(item);
}

BOOL TBHTabSelected(UIView *item) {
    return TBHItemSelected(item);
}

NSArray *TBHTabTitles(UIView *bar) {
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    if (bar) TBHCollectItems(bar, items);
    NSMutableArray *titles = [NSMutableArray arrayWithCapacity:items.count];
    // YouTube 21.43.5's tabs have no labels of their own: the known tabs are named in English.
    NSDictionary *known = @{ @"FEwhat_to_watch": @"Home", @"FEsubscriptions": @"Subscriptions", @"FEhistory": @"History", @"VLWL": @"Watch later",
                             @"FElibrary": @"You", @"FEyou": @"You", @"FEshorts": @"Shorts" };
    for (UIView *item in items) {
        NSString *identifier = TBHItemIdentifier(item);
        [titles addObject:TBHItemTitle(item) ?: (identifier ? known[identifier] : nil) ?: NSNull.null];
    }
    return titles;
}

NSString *TBHSelectedTabTitle(void) {
    UIView *bar = TBHFindBar();
    UIView *selected = bar ? TBHSelectedItem(bar) : nil;
    return selected ? TBHItemTitle(selected) : nil;
}


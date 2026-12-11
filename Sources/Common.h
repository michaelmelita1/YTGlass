// Shared by the YTGlass sources.
// Pure Objective-C runtime swizzling: no CydiaSubstrate / ElleKit dependency.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

// Replaces -[cls selectorName] with replacement and hands back the previous implementation.
// The method is added on cls first, so an inherited implementation isn't replaced for every subclass.
static inline BOOL TBHHookMethod(Class cls, NSString *selectorName, IMP replacement, IMP *original) {
    SEL selector = NSSelectorFromString(selectorName);
    Method method = cls ? class_getInstanceMethod(cls, selector) : NULL;
    if (method == NULL || replacement == NULL) return NO;
    IMP previous = method_getImplementation(method);
    if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method))) {
        method_setImplementation(class_getInstanceMethod(cls, selector), replacement);
    }
    if (original) *original = previous;
    return YES;
}

// Settings.m: feature switches (on unless switched off in YouTube's settings; read at launch).
extern NSString *const YTGTopBarKey; // no top bar, soft status bar edge, large titles (HideTopBar.m)
extern NSString *const YTGPlayerKey; // Liquid Glass player controls (PlayerGlass.m)
extern NSString *const YTGNativeMenusKey; // iOS menu for a video's long press and ⋯; hides the ⋯ below the player (NativeMenus.m)
extern NSString *const YTGSlideUpKey; // no slide-up animation when switching tabs (TabAnimation.m)
extern NSString *const YTGHomeTabsKey;          // no Subscriptions/Music/Live tabs at the top of Home (HomeTabs.m)
extern NSString *const YTGDeArrowTitlesKey;     // DeArrow community titles (DeArrow.m)
extern NSString *const YTGDeArrowThumbnailsKey; // DeArrow thumbnails (DeArrow.m)
extern NSString *const YTGHideAIKey;            // AiSList blocklist (AiSList.m)
extern NSString *const YTGHideSuspectedAIKey;   // AiSList warnlist (AiSList.m)
extern NSString *const YTGAutoSleepTimerKey;    // start YTPlus's sleep timer each night (SleepSchedule.m)
BOOL YTGFeatureEnabled(NSString *key);
BOOL YTGOptInEnabled(NSString *key); // off unless switched on
// Settings.m: the automatic sleep timer's start time (minutes after midnight) and length (minutes; 0 = end of video).
NSInteger YTGAutoSleepStartMinutes(void);
NSInteger YTGAutoSleepLengthMinutes(void);
// Settings.m: how search is shown (SearchButton.m).
typedef NS_ENUM(NSInteger, YTGSearchStyle) { YTGSearchOff = 0, YTGSearchSeparate = 1, YTGSearchInTabBar = 2 };
YTGSearchStyle YTGSearchMode(void);

// TabBarAutoHide.m: YouTube's tab bar (YTPivotBarView) on screen, or nil.
UIView *TBHFindBar(void);
// TabBarAutoHide.m: the selected tab's identifier (e.g. FEwhat_to_watch, FElibrary), or nil.
NSString *TBHSelectedTabIdentifier(void);
// TabBarAutoHide.m: the browse id of the page a view or controller belongs to (e.g. FEwhat_to_watch for Home, VLWL for
// Watch later), from the page's navigation endpoint; nil outside a browse page (the player, search, settings).
NSString *TBHPageIdentifier(UIResponder *from);
// TabBarAutoHide.m: the selected tab's label as YouTube shows it (in the app's language), or nil.
NSString *TBHSelectedTabTitle(void);
// TabBarAutoHide.m: every tab's label in YouTube's own order (YouTube's, else an English name; NSNull if unknown).
NSArray *TBHTabTitles(UIView *bar);

// TabBarAutoHide.m: YouTube's tab buttons (YTPivotBarItemView) in YouTube's order, hidden ones included; a button's tab
// identifier (nil if unknown) and whether it's selected.
NSArray<UIView *> *TBHTabItems(UIView *bar);
NSString *TBHTabIdentifier(UIView *item);
BOOL TBHTabSelected(UIView *item);

// SearchButton.m: opens YouTube's search (taps the top bar's search button).
void YTGOpenSearch(UIView *from);
// SystemTabBar.m: iOS's own tab bar in place of YouTube's (and YTPlus's), with Hold Home and the mini player fix.
extern NSString *const YTGSystemTabBarKey;
BOOL YTGSystemTabBarOn(void);
// SystemTabBar.m: while YouTube's slim status bar (YTPlus's sleep timer countdown) is on screen, its top and the top
// of the system tab bar's glass, in window points (NAN when not on screen). The bar is lifted above it.
CGFloat YTGSlimBarTop(void);
CGFloat YTGTabBarGlassTop(void);
// AiSList.m: how a feed section's protobuf is serialized (its -data); a workaround may point it elsewhere
// (YTPlusElementLock.m does, to read under its lock). Called on the main thread.
extern id (*YTGSectionDataReader)(id object);
// AiSList.m: whether an entry is from a listed channel (NO when Hide AI channels is off or its lists aren't loaded).
BOOL YTGAiSListBlocks(id entry);
// TabBarAutoHide.m: places the docked mini player again (after the system tab bar moved).
void TBHMiniReposition(void);

// HideTopBar.m: YES for a top bar (or wrapper) we made invisible. It still holds the page's search button.
BOOL TBHTopBarHiddenByUs(UIView *view);
// YES while YouTube must not move this list (HideTopBar.m: its inset update scrolling it back to the top).
BOOL THBHoldsOffset(UIScrollView *list);

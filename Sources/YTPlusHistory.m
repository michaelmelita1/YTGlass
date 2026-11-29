// YTPlusHistory
// Workaround for a YTPlus 6.0 bug: with YTPlus's "Hide Shorts" on, the History tab shows only its date headings (and the
// Shorts). YouTube 21.43.5 opens History's videos through a co-watch command rather than a plain watch link, and
// YTPlus's Shorts filter (in its -addSectionsFromArray: hook) takes every such video for a Short and removes it.
// Before History's sections go into YTPlus's hook, each section's list is copied; when YouTube's own method then asks
// for the sections' controllers (-sectionControllersForSectionRenderers:reloadingSectionControllerByRenderer:, which
// YTPlus doesn't hook), the videos YTPlus took out are put back in their places, in YouTube's own list. Nothing else is
// put back (Shorts in History come as a shelf of their own, left to YTPlus). Drop this file once YTPlus fixes it.
//
// Pure Objective-C runtime swizzling: no CydiaSubstrate / ElleKit dependency.

#import "Common.h"

static NSMapTable *YTHCopies; // History's sections being added → their lists as they came, until YouTube builds them

static BOOL YTHIsVideo(id entry) {
    SEL has = NSSelectorFromString(@"hasCompactVideoRenderer");
    return [entry respondsToSelector:has] && ((BOOL (*)(id, SEL))objc_msgSend)(entry, has);
}

static NSMutableArray *YTHContents(id section) {
    SEL getContents = NSSelectorFromString(@"contentsArray");
    if (![section respondsToSelector:getContents]) return nil;
    id contents = ((id (*)(id, SEL))objc_msgSend)(section, getContents);
    return [contents isKindOfClass:NSMutableArray.class] ? contents : nil;
}

// The videos taken out since the copy go back, in their places; everything else stays as YTPlus left it.
static void YTHPutBack(void) {
    for (id section in YTHCopies) {
        NSArray *before = [YTHCopies objectForKey:section];
        NSMutableArray *contents = YTHContents(section);
        if (contents == nil || contents.count >= before.count) continue;
        NSMutableArray *restored = [NSMutableArray arrayWithCapacity:before.count];
        for (id entry in before) {
            // Videos Hide AI channels took out (AiSList.m, also inside this call) stay out.
            if ([contents indexOfObjectIdenticalTo:entry] != NSNotFound || (YTHIsVideo(entry) && !YTGAiSListBlocks(entry))) [restored addObject:entry];
        }
        if (restored.count != contents.count) [contents setArray:restored];
    }
    [YTHCopies removeAllObjects];
}

static IMP OriginalAddSections, OriginalSectionControllers;
static NSInteger YTHDepth; // addSectionsFromArray: calls under way (it can be entered again from inside)

static void YTHAddSections(UIViewController *self, SEL _cmd, NSArray *sections) {
    NSString *page = [self respondsToSelector:NSSelectorFromString(@"browseID")] ? [self valueForKey:@"browseID"] : nil;
    if ([page isKindOfClass:NSString.class] && [page isEqualToString:@"FEhistory"]) {
        for (id section in sections) {
            NSArray *contents = YTHContents(section);
            if (contents.count) [YTHCopies setObject:[contents copy] forKey:section];
        }
    }
    YTHDepth++;
    ((void (*)(id, SEL, NSArray *))OriginalAddSections)(self, _cmd, sections);
    if (--YTHDepth == 0) [YTHCopies removeAllObjects];
}

static id YTHSectionControllers(id self, SEL _cmd, NSArray *sections, id reloading) {
    if (YTHCopies.count) YTHPutBack();
    return ((id (*)(id, SEL, NSArray *, id))OriginalSectionControllers)(self, _cmd, sections, reloading);
}

__attribute__((constructor)) static void YTHInit(void) {
    NSUserDefaults *ytplus = [[NSUserDefaults alloc] initWithSuiteName:@"com.dvntm.ytlite"];
    if (![ytplus boolForKey:@"hideShorts"]) return; // the filter only runs with Hide Shorts on
    YTHCopies = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsObjectPointerPersonality | NSPointerFunctionsStrongMemory
                                      valueOptions:NSPointerFunctionsStrongMemory];
    // Once every library's start-up code has run, so this wraps YTPlus's own hook of the same method.
    dispatch_async(dispatch_get_main_queue(), ^{
        Class collection = NSClassFromString(@"YTInnerTubeCollectionViewController");
        TBHHookMethod(collection, @"sectionControllersForSectionRenderers:reloadingSectionControllerByRenderer:",
                      (IMP)YTHSectionControllers, &OriginalSectionControllers);
        TBHHookMethod(collection, @"addSectionsFromArray:", (IMP)YTHAddSections, &OriginalAddSections);
    });
}

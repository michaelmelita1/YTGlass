// YTPlusHistory
// Workaround for a YTPlus 6.0 bug: with YTPlus's "Hide Shorts" on, the History tab shows only its date headings (and the
// Shorts). YouTube 21.43.5 opens History's videos through a co-watch command rather than a plain watch link, and
// YTPlus's Shorts filter (in its -addSectionsFromArray: hook) takes every such video for a Short and removes it.
// While History's sections go through that hook, the videos' lists refuse to drop their videos (Shorts in History come
// as a shelf of their own, which is left to YTPlus). Drop this file once YTPlus fixes it.
//
// Pure Objective-C runtime swizzling: no CydiaSubstrate / ElleKit dependency.

#import "Common.h"

// A list that keeps its videos (compactVideoRenderer entries) when asked to remove them.
@interface YTHKeepVideos : NSMutableArray
@property (nonatomic, strong) NSMutableArray *items;
@end

@implementation YTHKeepVideos

- (instancetype)init {
    if ((self = [super init])) _items = [NSMutableArray array];
    return self;
}

- (NSUInteger)count { return self.items.count; }
- (id)objectAtIndex:(NSUInteger)index { return [self.items objectAtIndex:index]; }
- (void)insertObject:(id)object atIndex:(NSUInteger)index { [self.items insertObject:object atIndex:index]; }
- (void)addObject:(id)object { [self.items addObject:object]; }
- (void)replaceObjectAtIndex:(NSUInteger)index withObject:(id)object { [self.items replaceObjectAtIndex:index withObject:object]; }
- (void)removeLastObject { if (![self isVideoAtIndex:self.items.count - 1]) [self.items removeLastObject]; }
- (void)removeObjectAtIndex:(NSUInteger)index { if (![self isVideoAtIndex:index]) [self.items removeObjectAtIndex:index]; }
- (void)removeObjectsInRange:(NSRange)range { [self removeObjectsAtIndexes:[NSIndexSet indexSetWithIndexesInRange:range]]; }

- (void)removeObjectsAtIndexes:(NSIndexSet *)indexes {
    NSMutableIndexSet *drop = [indexes mutableCopy];
    [indexes enumerateIndexesUsingBlock:^(NSUInteger index, __unused BOOL *stop) {
        if ([self isVideoAtIndex:index]) [drop removeIndex:index];
    }];
    [self.items removeObjectsAtIndexes:drop];
}

- (BOOL)isVideoAtIndex:(NSUInteger)index {
    if (index >= self.items.count) return NO;
    id entry = self.items[index];
    SEL has = NSSelectorFromString(@"hasCompactVideoRenderer");
    return [entry respondsToSelector:has] && ((BOOL (*)(id, SEL))objc_msgSend)(entry, has);
}

@end

static IMP OriginalAddSections;

static void YTHAddSections(UIViewController *self, SEL _cmd, NSArray *sections) {
    NSString *page = [self respondsToSelector:NSSelectorFromString(@"browseID")] ? [self valueForKey:@"browseID"] : nil;
    if (![page isKindOfClass:NSString.class] || ![page isEqualToString:@"FEhistory"]) {
        ((void (*)(id, SEL, NSArray *))OriginalAddSections)(self, _cmd, sections);
        return;
    }
    SEL getContents = NSSelectorFromString(@"contentsArray"), setContents = NSSelectorFromString(@"setContentsArray:");
    NSMutableArray *guarded = [NSMutableArray array];
    for (id section in sections) {
        if (![section respondsToSelector:getContents] || ![section respondsToSelector:setContents]) continue;
        NSArray *contents = ((id (*)(id, SEL))objc_msgSend)(section, getContents);
        if (![contents isKindOfClass:NSArray.class] || contents.count == 0) continue;
        YTHKeepVideos *keep = [YTHKeepVideos new];
        [keep.items addObjectsFromArray:contents];
        ((void (*)(id, SEL, id))objc_msgSend)(section, setContents, keep);
        [guarded addObject:section];
    }
    ((void (*)(id, SEL, NSArray *))OriginalAddSections)(self, _cmd, sections);
    // Back to ordinary lists, holding whatever was kept.
    for (id section in guarded) {
        YTHKeepVideos *keep = ((id (*)(id, SEL))objc_msgSend)(section, getContents);
        if ([keep isKindOfClass:YTHKeepVideos.class]) ((void (*)(id, SEL, id))objc_msgSend)(section, setContents, [keep.items mutableCopy]);
    }
}

__attribute__((constructor)) static void YTHInit(void) {
    NSUserDefaults *ytplus = [[NSUserDefaults alloc] initWithSuiteName:@"com.dvntm.ytlite"];
    if (![ytplus boolForKey:@"hideShorts"]) return; // the filter only runs with Hide Shorts on
    // Once every library's start-up code has run, so this wraps YTPlus's own hook of the same method.
    dispatch_async(dispatch_get_main_queue(), ^{
        TBHHookMethod(NSClassFromString(@"YTInnerTubeCollectionViewController"), @"addSectionsFromArray:",
                      (IMP)YTHAddSections, &OriginalAddSections);
    });
}

// YTPlusElementLock
// Workaround for a YTPlus 6.0 crash: YTPlus replaces -[YTIElementRenderer elementData] (each feed item's data) with its
// own, which runs YouTube's and then puts the data through its own processing. YouTube (Texture's ASDataController)
// asks for it from several background threads at once while it builds a feed's cells, and YTPlus's processing isn't
// safe to run on several threads together: phone crash logs show it touching freed objects on those threads, and
// memory it corrupted surfacing later (the image catalog, YouTube's data objects being freed).
// So only one thread at a time goes through YTPlus's elementData. The lock is recursive (the processing may ask for
// nested items' data); the main thread waits at most 20 ms for it and then goes ahead without it, so it can never be
// stuck behind a background thread (or hitch a feed while several are queued). Hide AI channels (AiSList.m) reads a
// feed's data through YTGSectionDataReader, which this file points at a locked reader. Only when YTPlus has replaced
// elementData. Drop this file once YTPlus fixes it (AiSList.m then reads without the lock).
//
// Pure Objective-C runtime swizzling: no CydiaSubstrate / ElleKit dependency.

#import "Common.h"
#import <dlfcn.h>

static NSRecursiveLock *YTELock;

static BOOL YTELockTake(void) {
    if (!NSThread.isMainThread) {
        [YTELock lock];
        return YES;
    }
    return [YTELock lockBeforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
}

static void YTELockRelease(BOOL taken) {
    if (taken) [YTELock unlock];
}

// AiSList's serialization of a section (YTGSectionDataReader), under the same lock.
static id YTELockedData(id object) {
    BOOL taken = YTELockTake();
    id data = nil;
    @try { data = ((id (*)(id, SEL))objc_msgSend)(object, @selector(data)); } @catch (__unused NSException *e) {}
    YTELockRelease(taken);
    return data;
}

static IMP OriginalElementData;

static id YTEElementData(id self, SEL _cmd) {
    BOOL taken = YTELockTake();
    id data = ((id (*)(id, SEL))OriginalElementData)(self, _cmd);
    YTELockRelease(taken);
    return data;
}

__attribute__((constructor)) static void YTEInit(void) {
    // Once every library's start-up code has run, so this wraps YTPlus's own replacement.
    dispatch_async(dispatch_get_main_queue(), ^{
        Class renderer = NSClassFromString(@"YTIElementRenderer");
        Method method = renderer ? class_getInstanceMethod(renderer, @selector(elementData)) : NULL;
        Dl_info info;
        if (method == NULL || !dladdr((void *)method_getImplementation(method), &info) || info.dli_fname == NULL ||
            strstr(info.dli_fname, "YTLite") == NULL) return; // not YTPlus's
        YTELock = [NSRecursiveLock new];
        YTELock.name = @"YTGlass.elementData";
        TBHHookMethod(renderer, @"elementData", (IMP)YTEElementData, &OriginalElementData);
        YTGSectionDataReader = YTELockedData;
    });
}

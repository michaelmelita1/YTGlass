// FloatingTabBarOff
// YouTube 21.47 tries a floating tab bar on some accounts (YTFloatingPivotBarView, switched on from YouTube's servers
// through +[YTFloatingBarExperiment enableFloatingBottomBar]). The Liquid Glass Tab Bar (SystemTabBar.m) is built on
// YouTube's usual bar (YTPivotBarView): with the floating one there is nothing for it to follow, and tapping a tab
// crashed in UIKit. So while the Liquid Glass Tab Bar is on, YouTube's experiment is turned off.
//
// Pure Objective-C runtime swizzling: no CydiaSubstrate / ElleKit dependency.

#import "Common.h"

static BOOL FTBNo(__unused id self, __unused SEL _cmd) { return NO; }

// Only when the method still returns a BOOL (a changed type means a changed meaning). classMethod: a + method.
static void FTBTurnOff(NSString *className, NSString *selectorName, BOOL classMethod) {
    Class cls = NSClassFromString(className);
    if (classMethod && cls) cls = object_getClass(cls);
    Method method = cls ? class_getInstanceMethod(cls, NSSelectorFromString(selectorName)) : NULL;
    if (method == NULL) return;
    char type[8] = { 0 };
    method_getReturnType(method, type, sizeof(type));
    if (strcmp(type, "B") == 0) TBHHookMethod(cls, selectorName, (IMP)FTBNo, NULL);
}

__attribute__((constructor)) static void FTBInit(void) {
    if (!YTGSystemTabBarOn()) return;
    @autoreleasepool {
        // The switch for YTFloatingPivotBarView (YouTube's Swift FloatingBarExperiment).
        FTBTurnOff(@"YTFloatingBarExperiment", @"enableFloatingBottomBar", YES);
        FTBTurnOff(@"YTColdConfig", @"immersiveWatchClientGlobalConfigIosEnableFloatyPivotBar", NO);
        FTBTurnOff(@"YTColdConfigImmersiveWatchClientGlobalConfigImpl", @"iosEnableFloatyPivotBar", NO);
        FTBTurnOff(@"YTAppView", @"isPivotBarFloating", NO);
    }
}

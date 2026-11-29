// SleepSchedule
// Starts YTPlus's sleep timer by itself each night: from the chosen time of day (Settings.m) until 6 in the morning,
// whenever a video is playing and YTPlus's timer isn't running, it's started for the chosen length (or to the end of the
// video). Playing means YouTube's Now Playing rate (what the Lock Screen shows) is above 0, so a video the timer has
// paused doesn't get a new one until it's played again. Turned off by hand (YTPlus's Turn off: -cancel while it runs,
// not the -cancel YTPlus makes itself when it starts a timer or the player closes), it stays off until the morning.
// YTPlus's timer: +[YTPSleepTimer sharedTimer], with -startForSeconds:, -startForEndOfVideo, -isRunning and -hasPlayer.
// Checked every 30 seconds and whenever YouTube comes to the front; the settings are read at each check.
//
// Pure Objective-C runtime: no CydiaSubstrate / ElleKit dependency.

#import "Common.h"

#import <MediaPlayer/MediaPlayer.h>

static const NSInteger SSMorningHour = 6; // the timer stops being started at 6:00
static NSString *const SSOffKey = @"YTGlass_AutoSleepTimerTurnedOff"; // when it was last turned off by hand

static BOOL SSAsk(id object, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    return [object respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

// Tonight's start time when now is between it and 6:00 the following morning (start times run from 18:00 to 04:00),
// else nil.
static NSDate *SSTonight(NSDate *now) {
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSInteger minutes = YTGAutoSleepStartMinutes();
    NSDate *start = [calendar dateBySettingHour:minutes / 60 minute:minutes % 60 second:0 ofDate:now options:0];
    if ([start compare:now] == NSOrderedDescending) start = [calendar dateByAddingUnit:NSCalendarUnitDay value:-1 toDate:start options:0];
    NSDate *morning = [calendar dateBySettingHour:SSMorningHour minute:0 second:0 ofDate:start options:0];
    if ([morning compare:start] != NSOrderedDescending) morning = [calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:morning options:0];
    return [now compare:morning] == NSOrderedAscending ? start : nil;
}

// A video playing now, by YouTube's Now Playing rate; without one there, by YTPlus's own player check.
static BOOL SSPlaying(id timer) {
    NSNumber *rate = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate];
    if ([rate isKindOfClass:NSNumber.class]) return rate.doubleValue > 0.0;
    return SSAsk(timer, @"hasPlayer");
}

static void SSCheck(void) {
    if (!YTGOptInEnabled(YTGAutoSleepTimerKey)) return;
    Class timerClass = NSClassFromString(@"YTPSleepTimer");
    SEL sharedSel = NSSelectorFromString(@"sharedTimer");
    if (![timerClass respondsToSelector:sharedSel]) return;
    NSDate *tonight = SSTonight([NSDate date]);
    if (tonight == nil) return;
    NSDate *off = [NSUserDefaults.standardUserDefaults objectForKey:SSOffKey];
    if ([off isKindOfClass:NSDate.class] && [off compare:tonight] != NSOrderedAscending) return; // turned off tonight
    id timer = ((id (*)(id, SEL))objc_msgSend)(timerClass, sharedSel);
    if (SSAsk(timer, @"isRunning") || !SSPlaying(timer)) return;
    NSInteger length = YTGAutoSleepLengthMinutes();
    SEL forSeconds = NSSelectorFromString(@"startForSeconds:"), forVideo = NSSelectorFromString(@"startForEndOfVideo");
    if (length > 0 && [timer respondsToSelector:forSeconds]) ((void (*)(id, SEL, double))objc_msgSend)(timer, forSeconds, length * 60.0);
    else if (length == 0 && [timer respondsToSelector:forVideo]) ((void (*)(id, SEL))objc_msgSend)(timer, forVideo);
}

// Turned off by hand: -cancel while the timer runs, from neither a start nor the player closing.
static NSInteger SSInside; // inside one of YTPlus's own calls that cancel
static IMP OriginalCancel, OriginalForSeconds, OriginalForVideo, OriginalForChapter, OriginalPlayerClosed;

static void SSCancel(id self, SEL _cmd) {
    // With time still left: a timer that ends (to the end of a video, or its last second) isn't one turned off.
    SEL remainingSel = NSSelectorFromString(@"remainingSeconds");
    double remaining = [self respondsToSelector:remainingSel] ? ((double (*)(id, SEL))objc_msgSend)(self, remainingSel) : 0.0;
    if (SSInside == 0 && remaining > 2.0 && SSAsk(self, @"isRunning") && SSTonight([NSDate date]))
        [NSUserDefaults.standardUserDefaults setObject:[NSDate date] forKey:SSOffKey];
    ((void (*)(id, SEL))OriginalCancel)(self, _cmd);
}

static void SSForSeconds(id self, SEL _cmd, double seconds) {
    SSInside++;
    ((void (*)(id, SEL, double))OriginalForSeconds)(self, _cmd, seconds);
    SSInside--;
}

static void SSForChapter(id self, SEL _cmd, double end) {
    SSInside++;
    ((void (*)(id, SEL, double))OriginalForChapter)(self, _cmd, end);
    SSInside--;
}

static void SSForVideo(id self, SEL _cmd) {
    SSInside++;
    ((void (*)(id, SEL))OriginalForVideo)(self, _cmd);
    SSInside--;
}

static void SSPlayerClosed(id self, SEL _cmd) {
    SSInside++;
    ((void (*)(id, SEL))OriginalPlayerClosed)(self, _cmd);
    SSInside--;
}

__attribute__((constructor)) static void SSInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"YTGlass_AutoSleepTimerLast"]; // 0.2.7~debug's once-a-night mark
        Class timerClass = NSClassFromString(@"YTPSleepTimer");
        if (timerClass == Nil) return; // YTPlus isn't there
        TBHHookMethod(timerClass, @"cancel", (IMP)SSCancel, &OriginalCancel);
        TBHHookMethod(timerClass, @"startForSeconds:", (IMP)SSForSeconds, &OriginalForSeconds);
        TBHHookMethod(timerClass, @"startForEndOfVideo", (IMP)SSForVideo, &OriginalForVideo);
        TBHHookMethod(timerClass, @"startForChapterEnd:", (IMP)SSForChapter, &OriginalForChapter);
        TBHHookMethod(timerClass, @"cancelIfPlayerClosed", (IMP)SSPlayerClosed, &OriginalPlayerClosed);
        NSTimer *timer = [NSTimer timerWithTimeInterval:30.0 repeats:YES block:^(__unused NSTimer *t) { SSCheck(); }];
        timer.tolerance = 5.0;
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *n) { SSCheck(); }];
    });
}

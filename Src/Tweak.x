#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>
#import <notify.h>
#import <time.h>

static NSString *const kDomain = @"com.jibo.thermal120";

// ---------- 偏好缓存 ----------
static BOOL gEnableThermal = YES, gEnable120 = YES;
static BOOL gLockBrightness = YES, gDisableAutoBrightness = YES, gSpoofThermal = YES, gDirectBacklight = YES;
static NSInteger gSpoofLevel = 0;          // 0=正常 1=轻微发热
static CGFloat gBrightness = 1.0;
static double gInterval = 2.0;
static BOOL gSafetyValve = YES, gSkipLowPower = YES, gSkipScreenOff = YES, gOnlyCharging = NO;
static BOOL g120Global = YES;
static BOOL gLowPower60 = YES, gForegroundOnly = NO, gThermalDropFPS = NO, gDisableProMotion = NO;
static BOOL gShowFPS = NO, gLogEnabled = NO, gSelfProtect = YES, gStartDelay = NO;
static NSInteger gTargetFPS = 120;
static NSDictionary *gAppFPS = nil;

static BOOL gIsSpringBoard = NO;
static BOOL gSelfProtectTripped = NO;   // 本次会话已临时降级
static BOOL gAppForeground = YES;
static BOOL gScreenLocked = NO;
static NSProcessInfoThermalState gRealThermal = NSProcessInfoThermalStateNominal;
static int gLockToken = 0;

static void JBDirectBacklight(CGFloat level);
static void JBApplyNow(void);
static void JBRestartTimer(void);

static void JBLog(NSString *msg) {
    if (!gLogEnabled) return;
    @try {
        NSString *dir = @"/var/mobile/Library/Logs";
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:dir])
            [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *path = [dir stringByAppendingPathComponent:@"JiBoThermal.log"];
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        if (![fm fileExistsAtPath:path]) {
            [fm createFileAtPath:path contents:data attributes:nil];
        } else {
            NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
            [fh seekToEndOfFile];
            [fh writeData:data];
            [fh closeFile];
        }
    } @catch (id e) {}
}

static void JBLoadPrefs(void) {
    CFPreferencesAppSynchronize((CFStringRef)kDomain);
    NSDictionary *p = CFBridgingRelease(CFPreferencesCopyMultiple(NULL, (CFStringRef)kDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    p = p ?: @{};
    gEnableThermal = p[@"enableThermal"] ? [p[@"enableThermal"] boolValue] : YES;
    gEnable120 = p[@"enable120"] ? [p[@"enable120"] boolValue] : YES;
    gLockBrightness = p[@"lockBrightness"] ? [p[@"lockBrightness"] boolValue] : YES;
    gDisableAutoBrightness = p[@"disableAutoBrightness"] ? [p[@"disableAutoBrightness"] boolValue] : YES;
    gSpoofThermal = p[@"spoofThermal"] ? [p[@"spoofThermal"] boolValue] : YES;
    gSpoofLevel = p[@"spoofLevel"] ? [p[@"spoofLevel"] integerValue] : 0;
    gDirectBacklight = p[@"directBacklight"] ? [p[@"directBacklight"] boolValue] : YES;
    gBrightness = p[@"brightness"] ? [p[@"brightness"] floatValue] : 1.0;
    gInterval = p[@"interval"] ? [p[@"interval"] doubleValue] : 2.0;
    if (gInterval < 1.0) gInterval = 1.0;
    gSafetyValve = p[@"safetyValve"] ? [p[@"safetyValve"] boolValue] : YES;
    gSkipLowPower = p[@"skipLowPower"] ? [p[@"skipLowPower"] boolValue] : YES;
    gSkipScreenOff = p[@"skipScreenOff"] ? [p[@"skipScreenOff"] boolValue] : YES;
    gOnlyCharging = p[@"onlyCharging"] ? [p[@"onlyCharging"] boolValue] : NO;
    g120Global = p[@"lock120Global"] ? [p[@"lock120Global"] boolValue] : YES;
    gLowPower60 = p[@"lowPower60"] ? [p[@"lowPower60"] boolValue] : YES;
    gForegroundOnly = p[@"foregroundOnly"] ? [p[@"foregroundOnly"] boolValue] : NO;
    gThermalDropFPS = p[@"thermalDropFPS"] ? [p[@"thermalDropFPS"] boolValue] : NO;
    gDisableProMotion = p[@"disableProMotion"] ? [p[@"disableProMotion"] boolValue] : NO;
    gShowFPS = p[@"showFPS"] ? [p[@"showFPS"] boolValue] : NO;
    gLogEnabled = p[@"logEnabled"] ? [p[@"logEnabled"] boolValue] : NO;
    gSelfProtect = p[@"selfProtect"] ? [p[@"selfProtect"] boolValue] : YES;
    gStartDelay = p[@"startDelay"] ? [p[@"startDelay"] boolValue] : NO;
    gTargetFPS = p[@"targetFPS"] ? [p[@"targetFPS"] integerValue] : 120;
    if (gTargetFPS < 30) gTargetFPS = 120;
    NSDictionary *apps = p[@"appFPS"];
    gAppFPS = [apps isKindOfClass:[NSDictionary class]] ? apps : @{};
}

// ---------- 状态查询 ----------
static BOOL JBLowPower(void) {
    return [[NSProcessInfo processInfo] isLowPowerModeEnabled];
}

static BOOL JBCharging(void) {
    UIDevice *d = [UIDevice currentDevice];
    if (!d.batteryMonitoringEnabled) d.batteryMonitoringEnabled = YES;
    UIDeviceBatteryState st = d.batteryState;
    return (st == UIDeviceBatteryStateCharging || st == UIDeviceBatteryStateFull);
}

static void JBRefreshLockState(void) {
    if (gLockToken == 0) {
        notify_register_check("com.apple.springboard.lockstate", &gLockToken);
    }
    if (gLockToken) {
        uint64_t st = 0;
        if (notify_get_state(gLockToken, &st) == NOTIFY_STATUS_OK) {
            if (st != 0) gScreenLocked = YES;
            else if ([UIScreen mainScreen].brightness > 0.005) gScreenLocked = NO;
        }
    }
    // 兜底：背光归零也当作息屏
    if ([UIScreen mainScreen].brightness < 0.005) gScreenLocked = YES;
}

// 亮度锁定此刻是否应当生效（安全阀 / 低电量 / 息屏 / 仅插电）
static BOOL JBBrightnessAllowed(void) {
    if (!gIsSpringBoard) return NO;
    if (!gEnableThermal || !gLockBrightness) return NO;
    if (gSafetyValve && gRealThermal >= NSProcessInfoThermalStateSerious) return NO;
    if (gSkipLowPower && JBLowPower()) return NO;
    if (gSkipScreenOff && gScreenLocked) return NO;
    if (gOnlyCharging && !JBCharging()) return NO;
    return YES;
}

// 当前进程的目标帧率，0 表示不干预
static NSInteger JB120Target(void) {
    if (!gEnable120) return 0;
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"";
    NSNumber *appValue = gAppFPS[bid];
    NSInteger fps = 0;
    if ([appValue isKindOfClass:[NSNumber class]]) {
        fps = [appValue integerValue];
    } else if (g120Global) {
        fps = gTargetFPS;
    }
    if (fps <= 0) return 0;
    if (gForegroundOnly && !gAppForeground) return 0;
    if (gLowPower60 && JBLowPower()) return 60;
    if (gThermalDropFPS) {
        if (gRealThermal >= NSProcessInfoThermalStateSerious) return MIN(fps, (NSInteger)60);
        if (gRealThermal == NSProcessInfoThermalStateFair) return MIN(fps, (NSInteger)90);
    }
    return fps;
}

// ---------- 私有接口 ----------
static void JBSetAutoBrightness(BOOL enabled) {
    @try {
        Class cls = NSClassFromString(@"BrightnessSystemClient");
        if (!cls) return;
        id client = [[cls alloc] init];
        if ([client respondsToSelector:@selector(setPropertyForKey:value:)]) {
            [client performSelector:@selector(setPropertyForKey:value:)
                         withObject:@"AutoBrightnessEnabled" withObject:@(enabled)];
        }
    } @catch (id e) {}
}

// IORegistryEntrySetCFProperty 在 iOS SDK 里被标 unavailable，运行时用 dlsym 取符号
typedef kern_return_t (*JBSetCFPropFn)(io_registry_entry_t, CFStringRef, CFTypeRef);
static JBSetCFPropFn JBSetCFProp(void) {
    static JBSetCFPropFn fn = NULL;
    if (!fn) fn = (JBSetCFPropFn)dlsym(RTLD_DEFAULT, "IORegistryEntrySetCFProperty");
    return fn;
}

static void JBDirectBacklight(CGFloat level) {
    if (!gDirectBacklight) return;
    @try {
        io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,
            IOServiceMatching("AppleARMBacklight"));
        if (!service) service = IOServiceGetMatchingService(kIOMainPortDefault,
            IOServiceMatching("AppleMobileBacklight"));
        if (!service) return;
        uint32_t value = (uint32_t)(level * 65535.0);
        CFNumberRef num = CFNumberCreate(NULL, kCFNumberSInt32Type, &value);
        JBSetCFPropFn setProp = JBSetCFProp();
        if (setProp) {
            setProp(service, CFSTR("brightness"), num);
            setProp(service, CFSTR("Brightness"), num);
        }
        if (num) CFRelease(num);
        IOObjectRelease(service);
    } @catch (id e) {}
}

// ---------- 定时器 ----------
@interface JBThermalTicker : NSObject
@end
@implementation JBThermalTicker
- (void)apply {
    // 顺带读一次 thermalState，让 hook 记录真实温度（结果丢弃，只为触发 hook）
    NSProcessInfoThermalState junkThermal = [NSProcessInfo processInfo].thermalState;
    (void)junkThermal;
    JBRefreshLockState();
    if (JBBrightnessAllowed()) {
        if (gDisableAutoBrightness) JBSetAutoBrightness(NO);
        UIScreen *screen = [UIScreen mainScreen];
        if (fabs(screen.brightness - gBrightness) > 0.01) screen.brightness = gBrightness;
        JBDirectBacklight(gBrightness);
        JBLog([NSString stringWithFormat:@"apply brightness=%.2f thermal=%ld", gBrightness, (long)gRealThermal]);
    }
}
- (void)tick:(NSTimer *)t { [self apply]; }
- (void)onBrightnessChanged:(NSNotification *)n { [self apply]; }
- (void)onThermalChanged:(NSNotification *)n {
    NSProcessInfoThermalState s = [NSProcessInfo processInfo].thermalState;
    (void)s;
    [self apply];
}
- (void)resetBootCount {
    CFPreferencesSetAppValue(CFSTR("bootCount"), (__bridge CFPropertyListRef)@0, (CFStringRef)kDomain);
    CFPreferencesAppSynchronize((CFStringRef)kDomain);
}
- (void)startNow {
    [self apply];
    JBRestartTimer();
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(onBrightnessChanged:) name:@"UIScreenBrightnessDidChangeNotification" object:nil];
    [nc addObserver:self selector:@selector(onThermalChanged:) name:@"NSProcessInfoThermalStateDidChangeNotification" object:nil];
    // 连续稳定跑满 60 秒就把启动计数清零，下次崩溃循环才是新一轮
    [self performSelector:@selector(resetBootCount) withObject:nil afterDelay:60.0];
}
- (void)startDelayed { [self performSelector:@selector(startNow) withObject:nil afterDelay:8.0]; }
@end

static JBThermalTicker *gTicker = nil;
static NSTimer *gTimer = nil;

static void JBRestartTimer(void) {
    if (!gIsSpringBoard) return;
    if (gTimer) { [gTimer invalidate]; gTimer = nil; }
    gTimer = [NSTimer scheduledTimerWithTimeInterval:gInterval target:gTicker
                                            selector:@selector(tick:) userInfo:nil repeats:YES];
}

static void JBApplyNow(void) {
    if (gTicker) [gTicker apply];
}

// ---------- 异常自保护：20 秒内连续启动 3 次就自动关掉两个总开关 ----------
static void JBSelfProtectBootCheck(void) {
    if (!gSelfProtect) return;
    CFPreferencesAppSynchronize((CFStringRef)kDomain);
    NSDictionary *p = CFBridgingRelease(CFPreferencesCopyMultiple(NULL, (CFStringRef)kDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    p = p ?: @{};
    double last = p[@"lastBoot"] ? [p[@"lastBoot"] doubleValue] : 0;
    NSInteger count = p[@"bootCount"] ? [p[@"bootCount"] integerValue] : 0;
    double now = (double)time(NULL);
    count = (now - last < 20.0) ? count + 1 : 1;
    CFPreferencesSetAppValue(CFSTR("lastBoot"), (__bridge CFPropertyListRef)@(now), (CFStringRef)kDomain);
    CFPreferencesSetAppValue(CFSTR("bootCount"), (__bridge CFPropertyListRef)@(count), (CFStringRef)kDomain);
    CFPreferencesAppSynchronize((CFStringRef)kDomain);
    if (count >= 4) {
        // 第 4 次才持久关闭，避免用户莫名发现开关被关
        CFPreferencesSetAppValue(CFSTR("enableThermal"), (__bridge CFPropertyListRef)@NO, (CFStringRef)kDomain);
        CFPreferencesSetAppValue(CFSTR("enable120"), (__bridge CFPropertyListRef)@NO, (CFStringRef)kDomain);
        CFPreferencesSetAppValue(CFSTR("lastSelfProtect"), (__bridge CFPropertyListRef)@(now), (CFStringRef)kDomain);
        CFPreferencesAppSynchronize((CFStringRef)kDomain);
        JBLog(@"self-protect persist: disabled both switches");
        gEnableThermal = NO;
        gEnable120 = NO;
    } else if (count >= 3) {
        // 只本次会话降级，重启一次就恢复
        gSelfProtectTripped = YES;
        JBLog(@"self-protect tripped: session-only downgrade");
        gEnableThermal = NO;
        gEnable120 = NO;
    }
}

// ---------- 系统热压力变化：立刻刷新真实温度（伪装开着时也拿得到真值） ----------
static void JBThermalPressureChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    NSProcessInfoThermalState s = [NSProcessInfo processInfo].thermalState;
    (void)s;
    if (gIsSpringBoard) JBApplyNow();
}

// ---------- 前台/后台（「只在前台锁」用） ----------
@interface JBAppObserver : NSObject
@end
@implementation JBAppObserver
- (void)onBackground { gAppForeground = NO; }
- (void)onThermal { NSProcessInfoThermalState s = [NSProcessInfo processInfo].thermalState; (void)s; }
- (void)onForeground { gAppForeground = YES; }
@end
static JBAppObserver *gAppObserver = nil;

// ---------- Hooks ----------
%hook NSProcessInfo
- (NSProcessInfoThermalState)thermalState {
    NSProcessInfoThermalState real = %orig;
    gRealThermal = real;
    if (gEnableThermal && gSpoofThermal) {
        return (gSpoofLevel == 1) ? NSProcessInfoThermalStateFair : NSProcessInfoThermalStateNominal;
    }
    return real;
}
%end

%hook UIScreen
- (void)setBrightness:(CGFloat)brightness {
    if (JBBrightnessAllowed()) brightness = gBrightness;
    %orig(brightness);
}
- (NSInteger)maximumFramesPerSecond {
    NSInteger orig = %orig;
    if (JB120Target() > 0 && orig >= 120) return 120;
    return orig;
}
%end

%hook CADisplayLink
- (void)setPreferredFrameRateRange:(CAFrameRateRange)range {
    NSInteger fps = JB120Target();
    if (fps > 0) {
        float f = (float)fps;
        if (gDisableProMotion) {
            range.minimum = f; range.maximum = f; range.preferred = f;
        } else {
            range.minimum = MIN(f, 60.0f); range.maximum = 120.0f; range.preferred = f;
        }
    }
    %orig(range);
}
- (void)setPreferredFramesPerSecond:(NSInteger)fps {
    NSInteger target = JB120Target();
    if (target > 0) fps = target;
    %orig(fps);
}
%end

static void JBPrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    JBLoadPrefs();
    JBApplyNow();
    JBRestartTimer();
}

%ctor {
    gIsSpringBoard = [[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.springboard"];
    JBLoadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, JBPrefsChanged,
        CFSTR("com.jibo.thermal120/prefsChanged"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, JBThermalPressureChanged,
        CFSTR("com.apple.system.thermalpressurelevel"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    gTicker = [[JBThermalTicker alloc] init];
    if (gIsSpringBoard) {
        JBSelfProtectBootCheck();
        JBLog([NSString stringWithFormat:@"springboard ctor, interval=%.0f delay=%d", gInterval, (int)gStartDelay]);
        if (gStartDelay) {
            [gTicker performSelectorOnMainThread:@selector(startDelayed) withObject:nil waitUntilDone:NO];
        } else {
            [gTicker performSelectorOnMainThread:@selector(startNow) withObject:nil waitUntilDone:NO];
        }
    } else {
        gAppObserver = [[JBAppObserver alloc] init];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:gAppObserver selector:@selector(onBackground)
                   name:UIApplicationDidEnterBackgroundNotification object:nil];
        [nc addObserver:gAppObserver selector:@selector(onForeground)
                   name:UIApplicationWillEnterForegroundNotification object:nil];
        [nc addObserver:gAppObserver selector:@selector(onThermal)
                   name:@"NSProcessInfoThermalStateDidChangeNotification" object:nil];
    }
}

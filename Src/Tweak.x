// 季伯温控/120hz  0.2.6  ——  主插件
//
// 相对 0.2.5 修的（每一条都是"开关开着却没效果"的真因）：
//  1. 自动亮度关不掉 → BrightnessSystemClient 方法名错（setPropertyForKey:value: 不存在），
//     且从没 dlopen 过 CoreBrightness，类根本拿不到。
//  2. 改设置无反应  → 只用了 kCFPreferencesCurrentUser，配合 PSListController 的
//     `defaults` 属性才对齐；0.2.5 里设置页也不是所有控件都写了 defaults。
//  3. 亮度不拉回    → NSTimer 在 %ctor 挂到未运行的 runloop；且 %ctor 不在主线程。
//  4. 亮度自激抖动  → setBrightness hook 内写回 + UIScreenBrightnessDidChange 又触发。
//  5. 视频变卡      → CADisplayLink 把 24/30 帧硬抬到 120。
//  6. 120 根本不来  → 没补 CADisableMinimumFrameDurationOnPhone，系统无条件压 60。
//  7. 全程无反馈    → SpringBoard 把运行状态写进独立诊断域，设置页可见。
//  8. 设置页自我污染 → com.apple.Preferences 里不伪装、不锁亮度、不改帧率。
//  9. 视频/动画被抬 → 同上 5。
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <IOKit/IOKitLib.h>
#import <notify.h>
#import <dlfcn.h>
#import <unistd.h>
#import <time.h>

#define JB_CFG_DOMAIN   @"com.jibo.thermal120"
#define JB_DIAG_DOMAIN  @"com.jibo.thermal120.diag"

#pragma mark - 配置缓存

static BOOL gEnableThermal = YES, gEnable120 = YES;
static BOOL gLockBrightness = YES, gDisableAutoBrightness = YES;
static BOOL gSpoofThermal = YES, gDirectBacklight = YES;
static NSInteger gSpoofLevel = 0;
static CGFloat gBrightness = 1.0;
static double gInterval = 2.0;
static BOOL gSafetyValve = YES, gSkipLowPower = YES, gSkipScreenOff = YES, gOnlyCharging = NO;
static BOOL g120Global = YES, gLowPower60 = YES, gForegroundOnly = NO;
static BOOL gThermalDropFPS = NO, gDisableProMotion = NO;
static BOOL gLogEnabled = NO, gSelfProtect = YES, gStartDelay = NO;
static NSInteger gTargetFPS = 120;
static NSDictionary *gAppFPS = @{};

#pragma mark - 运行时状态

static NSString *gBundleID = @"";
static BOOL gIsSpringBoard = NO;
static BOOL gIsPrefsApp = NO;
static BOOL gCanWriteLog = NO;
static BOOL gMuted = NO;
static BOOL gSelfProtectTripped = NO;
static BOOL gAppForeground = YES;
static BOOL gScreenLocked = NO;
static NSProcessInfoThermalState gRealThermal = NSProcessInfoThermalStateNominal;
static int gLockToken = 0;
static double gLastLockRefresh = -100;
static BOOL gLowPowerCached = NO;
static double gLastLowPowerRead = -100;
static BOOL gChargingCached = NO;
static double gLastChargingRead = -100;
static int gABLastWant = -1;
static int gLastBacklightResult = -99;
static int gBoostDecision = -1;

static void JBApplyNow(void);
static void JBRestartTimer(void);
static void JBInvalidateCaches(void);

#pragma mark - 日志

static void JBLog(NSString *msg) {
    if (!gLogEnabled || !gCanWriteLog) return;
    @try {
        NSString *dir = @"/var/mobile/Library/Logs";
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:dir])
            [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *path = [dir stringByAppendingPathComponent:@"JiBoThermal.log"];
        NSData *data = [[NSString stringWithFormat:@"%@ [%@] %@\n",
                         [NSDate date], gIsSpringBoard ? @"SB" : gBundleID, msg]
                        dataUsingEncoding:NSUTF8StringEncoding];
        if (![fm fileExistsAtPath:path]) {
            [fm createFileAtPath:path contents:data attributes:nil];
        } else {
            NSDictionary *attr = [fm attributesOfItemAtPath:path error:NULL];
            if ([[attr objectForKey:NSFileSize] unsignedLongLongValue] > 256 * 1024)
                [fm removeItemAtPath:path error:NULL];
            NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
            if (fh) { [fh seekToEndOfFile]; [fh writeData:data]; [fh closeFile]; }
        }
    } @catch (NSException *e) {}
}

#pragma mark - 偏好读写（CFPreferences，标准通道）

// ★ 只用一个通道：CurrentUser + AnyHost。
//   PSListController 的 `defaults` 属性用的就是这一套，落在
//   /var/mobile/Library/Preferences/com.jibo.thermal120.plist。
//   设置 App 与 SpringBoard 都跑在 mobile 身份下，读的是同一份文件。
static NSDictionary *JBReadDomain(NSString *domain) {
    @try {
        CFPreferencesAppSynchronize((CFStringRef)domain);
        CFDictionaryRef d = CFPreferencesCopyMultiple(NULL, (CFStringRef)domain,
                                                      kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (!d) return @{};
        NSDictionary *o = (__bridge_transfer NSDictionary *)d;
        return [o isKindOfClass:[NSDictionary class]] ? o : @{};
    } @catch (NSException *e) { return @{}; }
}

// 整份替换：新 dict 里没有的键会被删掉（这样"恢复默认"才真能清干净）
static void JBWriteDomain(NSString *domain, NSDictionary *dict) {
    @try {
        NSDictionary *nw = dict ?: @{};
        NSMutableArray *drop = [NSMutableArray array];
        CFDictionaryRef cur = CFPreferencesCopyMultiple(NULL, (CFStringRef)domain,
                                                        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (cur) {
            NSDictionary *c = (__bridge_transfer NSDictionary *)cur;
            if ([c isKindOfClass:[NSDictionary class]])
                for (id k in c) if (![nw objectForKey:k]) [drop addObject:k];
        }
        CFPreferencesSetMultiple((__bridge CFDictionaryRef)nw,
                                 (__bridge CFArrayRef)(drop.count ? drop : nil),
                                 (CFStringRef)domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        CFPreferencesAppSynchronize((CFStringRef)domain);
    } @catch (NSException *e) {}
}

static void JBLoadPrefs(void) {
    @try {
        NSDictionary *p = JBReadDomain(JB_CFG_DOMAIN);
        NSNumber *(^n)(NSString *) = ^NSNumber *(NSString *k) {
            id v = [p objectForKey:k];
            return [v isKindOfClass:[NSNumber class]] ? v : nil;
        };
        // 0.2.5 用的是 enabled，升级后沿用旧值
        gEnableThermal = n(@"enableThermal") ? [n(@"enableThermal") boolValue]
                       : (n(@"enabled") ? [n(@"enabled") boolValue] : YES);
        gEnable120        = n(@"enable120")            ? [n(@"enable120") boolValue] : YES;
        gLockBrightness   = n(@"lockBrightness")       ? [n(@"lockBrightness") boolValue] : YES;
        gDisableAutoBrightness = n(@"disableAutoBrightness") ? [n(@"disableAutoBrightness") boolValue] : YES;
        gSpoofThermal     = n(@"spoofThermal")         ? [n(@"spoofThermal") boolValue] : YES;
        gSpoofLevel       = n(@"spoofLevel")           ? [n(@"spoofLevel") integerValue] : 0;
        gDirectBacklight  = n(@"directBacklight")      ? [n(@"directBacklight") boolValue] : YES;
        gBrightness       = n(@"brightness")           ? [n(@"brightness") floatValue] : 1.0;
        if (gBrightness < 0.0) gBrightness = 0.0;
        if (gBrightness > 1.0) gBrightness = 1.0;
        gInterval         = n(@"interval")             ? [n(@"interval") doubleValue] : 2.0;
        if (gInterval < 0.5) gInterval = 0.5;
        gSafetyValve      = n(@"safetyValve")          ? [n(@"safetyValve") boolValue] : YES;
        gSkipLowPower     = n(@"skipLowPower")         ? [n(@"skipLowPower") boolValue] : YES;
        gSkipScreenOff    = n(@"skipScreenOff")        ? [n(@"skipScreenOff") boolValue] : YES;
        gOnlyCharging     = n(@"onlyCharging")         ? [n(@"onlyCharging") boolValue] : NO;
        g120Global        = n(@"lock120Global")        ? [n(@"lock120Global") boolValue] : YES;
        gLowPower60       = n(@"lowPower60")           ? [n(@"lowPower60") boolValue] : YES;
        gForegroundOnly   = n(@"foregroundOnly")       ? [n(@"foregroundOnly") boolValue] : NO;
        gThermalDropFPS   = n(@"thermalDropFPS")       ? [n(@"thermalDropFPS") boolValue] : NO;
        gDisableProMotion = n(@"disableProMotion")     ? [n(@"disableProMotion") boolValue] : NO;
        gLogEnabled       = n(@"logEnabled")           ? [n(@"logEnabled") boolValue] : NO;
        gSelfProtect      = n(@"selfProtect")          ? [n(@"selfProtect") boolValue] : YES;
        gStartDelay       = n(@"startDelay")           ? [n(@"startDelay") boolValue] : NO;
        gTargetFPS        = n(@"targetFPS")            ? [n(@"targetFPS") integerValue] : 120;
        if (gTargetFPS < 30) gTargetFPS = 120;
        id apps = [p objectForKey:@"appFPS"];
        gAppFPS = [apps isKindOfClass:[NSDictionary class]] ? apps : @{};
    } @catch (NSException *e) {}
}

// 只改一个键：读全量 → 改 → 整份写回，不会把别的键冲掉
static void JBSetConfig(NSString *key, id value) {
    @try {
        NSMutableDictionary *d = [JBReadDomain(JB_CFG_DOMAIN) mutableCopy];
        if (!d) d = [NSMutableDictionary dictionary];
        if (value) d[key] = value; else [d removeObjectForKey:key];
        JBWriteDomain(JB_CFG_DOMAIN, d);
    } @catch (NSException *e) {}
}

#pragma mark - 状态查询（全部带缓存，热路径不能做 IPC）

static BOOL JBLowPower(void) {
    double now = CACurrentMediaTime();
    if (now - gLastLowPowerRead < 3.0) return gLowPowerCached;
    gLastLowPowerRead = now;
    @try { gLowPowerCached = [[NSProcessInfo processInfo] isLowPowerModeEnabled]; }
    @catch (NSException *e) {}
    return gLowPowerCached;
}

static BOOL JBCharging(void) {
    double now = CACurrentMediaTime();
    if (now - gLastChargingRead < 2.0) return gChargingCached;
    gLastChargingRead = now;
    @try {
        UIDevice *d = [UIDevice currentDevice];
        if (!d.batteryMonitoringEnabled) d.batteryMonitoringEnabled = YES;
        UIDeviceBatteryState st = d.batteryState;
        gChargingCached = (st == UIDeviceBatteryStateCharging || st == UIDeviceBatteryStateFull);
    } @catch (NSException *e) { gChargingCached = NO; }
    return gChargingCached;
}

static void JBRefreshLockState(void) {
    double now = CACurrentMediaTime();
    if (now - gLastLockRefresh < 0.5) return;
    gLastLockRefresh = now;
    @try {
        if (gLockToken == 0) {
            int tok = 0;
            if (notify_register_check("com.apple.springboard.lockstate", &tok) == NOTIFY_STATUS_OK)
                gLockToken = tok;
        }
        if (gLockToken) {
            uint64_t st = 0;
            // ★ 必须双向赋值：只写 YES 不写 NO 会让息屏一次之后就永久认为锁着，
            //   亮度再也拉不回来（0.2.5 里锁屏开关关着时反而正常，开着就废了）
            if (notify_get_state(gLockToken, &st) == NOTIFY_STATUS_OK) {
                gScreenLocked = (st != 0);
                return;
            }
        }
    } @catch (NSException *e) {}
    // 拿不到 token 时退回亮度判据
    gScreenLocked = ([UIScreen mainScreen].brightness < 0.005);
}

// setBrightness: 每帧都可能被调 → 0.25 秒结果缓存
static BOOL JBBrightnessAllowedUncached(void) {
    if (gMuted || !gEnableThermal || !gLockBrightness) return NO;
    if (gSafetyValve && gRealThermal >= NSProcessInfoThermalStateSerious) return NO;
    if (gSkipLowPower && JBLowPower()) return NO;
    if (gSkipScreenOff && gScreenLocked) return NO;
    if (gOnlyCharging && !JBCharging()) return NO;
    return YES;
}

static double gLastAllowCalc = -100;
static BOOL gLastAllowValue = NO;

static BOOL JBBrightnessAllowed(void) {
    if (!gIsSpringBoard || gIsPrefsApp) return NO;
    double now = CACurrentMediaTime();
    if (now - gLastAllowCalc < 0.25) return gLastAllowValue;
    gLastAllowCalc = now;
    gLastAllowValue = JBBrightnessAllowedUncached();
    return gLastAllowValue;
}

static void JBInvalidateCaches(void) {
    gLastAllowCalc = -100;
    gBoostDecision = -1;
}

static NSInteger JB120Target(void) {
    if (gMuted || !gEnable120 || gIsPrefsApp) return 0;
    NSInteger fps = 0;
    id appValue = [gAppFPS objectForKey:gBundleID];
    if ([appValue isKindOfClass:[NSNumber class]]) {
        fps = [appValue integerValue];
    } else if (g120Global) {
        fps = gTargetFPS;
    }
    if (fps <= 0) return 0;
    if (gForegroundOnly && !gAppForeground) return 0;
    if (gLowPower60 && JBLowPower()) return MIN(fps, (NSInteger)60);
    if (gThermalDropFPS) {
        if (gRealThermal >= NSProcessInfoThermalStateSerious) return MIN(fps, (NSInteger)60);
        if (gRealThermal == NSProcessInfoThermalStateFair) return MIN(fps, (NSInteger)90);
    }
    return fps;
}

// 只有在目标 > 60 时才需要去解锁系统 60 帧上限
static BOOL JBProMotionNeeded(void) {
    if (gBoostDecision >= 0) return gBoostDecision == 1;
    BOOL need = NO;
    if (!gIsPrefsApp && !gMuted && gEnable120 && JB120Target() > 60) need = YES;
    gBoostDecision = need ? 1 : 0;
    return need;
}

#pragma mark - 自动亮度

// BrightnessSystemClient 在 CoreBrightness 私有框架里，未加载就 NSClassFromString 不到
static void JBDlopenCoreBrightness(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW);
    dlopen("/System/Library/PrivateFrameworks/BrightnessSystem.framework/BrightnessSystem", RTLD_NOW);
}

// ★ 真实方法：- (BOOL)setProperty:(id)value forKey:(id)key
//   0.2.5 写的 setPropertyForKey:value: 根本不存在 → 永远静默失败
static BOOL JBSetAutoBrightnessInternal(BOOL enabled) {
    @try {
        static id client = nil;
        static BOOL inited = NO;
        if (!inited) {
            inited = YES;
            JBDlopenCoreBrightness();
            Class cls = NSClassFromString(@"BrightnessSystemClient");
            if (cls) {
                @try { client = [[cls alloc] init]; } @catch (NSException *e) { client = nil; }
            }
        }
        if (!client) return NO;
        NSNumber *v = @(enabled);
        NSString *key = @"AutoBrightnessEnabled";
        if ([client respondsToSelector:@selector(setProperty:forKey:)]) {
            ((BOOL (*)(id, SEL, id, id))objc_msgSend)(client, @selector(setProperty:forKey:), v, key);
            return YES;
        }
        if ([client respondsToSelector:@selector(setProperty:forKey:andReply:)]) {
            ((void (*)(id, SEL, id, id, id))objc_msgSend)(client,
                @selector(setProperty:forKey:andReply:), v, key, nil);
            return YES;
        }
    } @catch (NSException *e) {}
    return NO;
}

static void JBSetAutoBrightness(BOOL enabled) {
    int want = enabled ? 1 : 0;
    if (gABLastWant == want) return;      // 状态没变不重复打 IPC
    BOOL ok = JBSetAutoBrightnessInternal(enabled);
    gABLastWant = want;
    if (!ok) JBLog(@"AutoBrightness 接口不可用");
}

// 只有我们自己关过（==1）才需要还原，否则会把用户手动关掉的自动亮度打开
static BOOL JBWeDisabledAutoBrightness(void) { return gABLastWant == 1; }

typedef kern_return_t (*JBSetCFPropFn)(io_registry_entry_t, CFStringRef, CFTypeRef);

static JBSetCFPropFn JBSetCFProp(void) {
    static JBSetCFPropFn fn = NULL;
    if (!fn) fn = (JBSetCFPropFn)dlsym(RTLD_DEFAULT, "IORegistryEntrySetCFProperty");
    return fn;
}

// 直写背光：SpringBoard 一般没有 backlight 写权限，非 0 返回值就是没成功。
// 结果写进诊断域，设置页能看见，免得又是"开着但没效果"。
static void JBDirectBacklight(CGFloat level) {
    if (!gDirectBacklight) return;
    JBSetCFPropFn setProp = JBSetCFProp();
    if (!setProp) { gLastBacklightResult = -1; return; }
    io_service_t service = 0;
    @try {
        service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("backlight"));
        if (!service) service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleARMBacklight"));
        if (!service) service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleMobileBacklight"));
        if (!service) { gLastBacklightResult = -2; return; }
        uint32_t value = (uint32_t)(level * 65535.0);
        CFNumberRef num = CFNumberCreate(NULL, kCFNumberSInt32Type, &value);
        kern_return_t kr = setProp(service, CFSTR("brightness"), num);
        if (kr != KERN_SUCCESS) kr = setProp(service, CFSTR("Brightness"), num);
        gLastBacklightResult = (int)kr;
        if (num) CFRelease(num);
    } @catch (NSException *e) { gLastBacklightResult = -3; }
    if (service) IOObjectRelease(service);
}

#pragma mark - 诊断回写（独立域，绝不碰用户配置）

static void JBWriteStatus(BOOL allowed, BOOL wroteBrightness) {
    static double lastWrite = 0;
    static BOOL lastAllowed = NO;
    static int lastBL = -999;
    static NSInteger lastThermal = -1;
    static int lastTarget = -1;

    int target = (int)JB120Target();
    double now = CACurrentMediaTime();
    BOOL changed = (allowed != lastAllowed) || (gLastBacklightResult != lastBL)
                || ((NSInteger)gRealThermal != lastThermal) || (target != lastTarget)
                || wroteBrightness;
    if (!changed && (now - lastWrite < 10.0)) return;
    lastWrite = now; lastAllowed = allowed; lastBL = gLastBacklightResult;
    lastThermal = (NSInteger)gRealThermal; lastTarget = target;

    JBWriteDomain(JB_DIAG_DOMAIN, @{
        @"diagTick": @([[NSDate date] timeIntervalSince1970]),
        @"diagAllowed": @(allowed),
        @"diagWrote": @(wroteBrightness),
        @"diagBacklight": @(gLastBacklightResult),
        @"diagRealThermal": @((NSInteger)gRealThermal),
        @"diagLocked": @(gScreenLocked),
        @"diagInterval": @(gInterval),
        @"diagVersion": @"0.2.6",
        @"diagTargetFPS": @(target),
        @"diagPID": @(getpid()),
    });
}

#pragma mark - 定时器（dispatch_source，不受 runloop mode / 锁屏影响）

static dispatch_source_t gTimerSource = NULL;

static void JBStopTimer(void) {
    if (gTimerSource) {
        dispatch_source_cancel(gTimerSource);
        gTimerSource = NULL;
    }
}

static void JBRestartTimer(void) {
    if (!gIsSpringBoard) return;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ JBRestartTimer(); });
        return;
    }
    JBStopTimer();
    uint64_t ns = (uint64_t)(gInterval * (double)NSEC_PER_SEC);
    if (ns < (uint64_t)(500 * NSEC_PER_MSEC)) ns = (uint64_t)(500 * NSEC_PER_MSEC);
    gTimerSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!gTimerSource) return;
    dispatch_source_set_timer(gTimerSource, dispatch_time(DISPATCH_TIME_NOW, ns), ns, ns / 4);
    dispatch_source_set_event_handler(gTimerSource, ^{ JBApplyNow(); });
    dispatch_resume(gTimerSource);
}

#pragma mark - 主循环

@interface JBThermalTicker : NSObject
@end

@implementation JBThermalTicker
- (void)apply {
    if (!gIsSpringBoard || gIsPrefsApp) return;
    NSProcessInfoThermalState junk = [NSProcessInfo processInfo].thermalState;  // 触发 hook 记录真值
    (void)junk;
    JBRefreshLockState();

    BOOL allowed = JBBrightnessAllowed();
    BOOL wrote = NO;
    UIScreen *screen = [UIScreen mainScreen];

    if (allowed) {
        if (gDisableAutoBrightness) JBSetAutoBrightness(NO);
        if (fabs(screen.brightness - gBrightness) > 0.01) {
            screen.brightness = gBrightness;
            wrote = YES;
        }
        JBDirectBacklight(gBrightness);
    } else if (JBWeDisabledAutoBrightness()) {
        // 被安全阀 / 低电量 / 息屏放开时，把自动亮度还回去（只还我们自己关掉的那次）
        JBSetAutoBrightness(YES);
    }
    JBWriteStatus(allowed, wrote);
    gLastAllowCalc = -100;
}

- (void)onBrightnessChanged:(NSNotification *)n {
    if (!gIsSpringBoard || gIsPrefsApp) return;
    // 系统调光会连发好几次通知，不节流会和 hook 打架
    static double last = 0;
    double now = CACurrentMediaTime();
    if (now - last < 0.3) return;
    last = now;
    [self apply];
}

- (void)onThermalChanged:(NSNotification *)n {
    NSProcessInfoThermalState s = [NSProcessInfo processInfo].thermalState;
    (void)s;
    [self apply];
}

- (void)resetBootCount {
    // 触发过自保护就保留痕迹，别让 60 秒清零把它抹了
    if (gSelfProtectTripped || gMuted) return;
    JBSetConfig(@"bootCount", @0);
}

- (void)startNow {
    [self apply];
    JBRestartTimer();
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(onBrightnessChanged:)
               name:@"UIScreenBrightnessDidChangeNotification" object:nil];
    [nc addObserver:self selector:@selector(onThermalChanged:)
               name:@"NSProcessInfoThermalStateDidChangeNotification" object:nil];
    [self performSelector:@selector(resetBootCount) withObject:nil afterDelay:60.0];
}

- (void)startDelayed { [self performSelector:@selector(startNow) withObject:nil afterDelay:8.0]; }
@end

static JBThermalTicker *gTicker = nil;

static void JBApplyNow(void) {
    if (!gIsSpringBoard) return;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (gTicker) [gTicker apply]; });
        return;
    }
    if (gTicker) [gTicker apply];
}

#pragma mark - 异常自保护

static void JBSelfProtectBootCheck(void) {
    if (!gSelfProtect) return;
    @try {
        NSDictionary *p = JBReadDomain(JB_CFG_DOMAIN);
        double last = [[p objectForKey:@"lastBoot"] doubleValue];
        NSInteger count = [[p objectForKey:@"bootCount"] integerValue];
        double now = (double)time(NULL);
        count = (now - last < 20.0) ? count + 1 : 1;
        JBSetConfig(@"lastBoot", @(now));
        JBSetConfig(@"bootCount", @(count));
        if (count >= 4) {
            JBSetConfig(@"enableThermal", @NO);
            JBSetConfig(@"enable120", @NO);
            JBSetConfig(@"lastSelfProtect", @(now));
            gSelfProtectTripped = YES;
            gMuted = YES;
            JBLog(@"self-protect persist: 已持久关闭两个开关");
        } else if (count >= 3) {
            gSelfProtectTripped = YES;
            gMuted = YES;
            JBLog(@"self-protect tripped: 本次会话静音");
        }
    } @catch (NSException *e) {}
}

#pragma mark - 通知回调（线程不确定，全扔主线程）

static void JBThermalPressureChanged(CFNotificationCenterRef c, void *o, CFStringRef n,
                                     const void *obj, CFDictionaryRef u) {
    NSProcessInfoThermalState s = [NSProcessInfo processInfo].thermalState;
    (void)s;
    dispatch_async(dispatch_get_main_queue(), ^{ JBApplyNow(); });
}

static void JBConfigChanged(CFNotificationCenterRef c, void *o, CFStringRef n,
                            const void *obj, CFDictionaryRef u) {
    dispatch_async(dispatch_get_main_queue(), ^{
        JBLoadPrefs();
        gMuted = NO;                    // 用户动过设置就取消本次会话静音
        gSelfProtectTripped = NO;
        gABLastWant = -1;               // 允许重新下发自动亮度
        gLastChargingRead = -100;
        gLastLowPowerRead = -100;
        JBInvalidateCaches();
        if (gIsSpringBoard) {
            JBApplyNow();
            JBRestartTimer();
        }
    });
}

#pragma mark - 前台/后台观察

@interface JBAppObserver : NSObject
@end

@implementation JBAppObserver
- (void)onBackground { gAppForeground = NO; }
- (void)onForeground { gAppForeground = YES; }
- (void)onPower {
    gLastLowPowerRead = -100;
    gLastChargingRead = -100;
    JBInvalidateCaches();
    (void)JBLowPower();
}
@end

static JBAppObserver *gAppObserver = nil;

#pragma mark - Hooks

%hook NSProcessInfo
- (NSProcessInfoThermalState)thermalState {
    NSProcessInfoThermalState real = %orig;
    gRealThermal = real;
    if (gIsPrefsApp || gMuted) return real;      // 设置页永远看真值
    if (gEnableThermal && gSpoofThermal)
        return (gSpoofLevel == 1) ? NSProcessInfoThermalStateFair
                                  : NSProcessInfoThermalStateNominal;
    return real;
}
%end

%hook UIScreen
- (void)setBrightness:(CGFloat)brightness {
    if (JBBrightnessAllowed() && fabs(brightness - gBrightness) > 0.01)
        brightness = gBrightness;
    %orig(brightness);
}

- (NSInteger)maximumFramesPerSecond {
    NSInteger orig = %orig;
    if (gIsPrefsApp) return orig;
    NSInteger t = JB120Target();
    if (t > orig && orig >= 90) return t;
    return orig;
}
%end

// ★ 120Hz 的真正开关：CoreAnimation 只认 Info.plist 里的
//   CADisableMinimumFrameDurationOnPhone = YES，缺了它系统无条件压 60 帧，
//   光改 CADisplayLink 的 preferredFrameRateRange 一点用都没有。
%hook NSBundle
- (id)objectForInfoDictionaryKey:(NSString *)key {
    id v = %orig;
    if (v) return v;
    if (![key isEqualToString:@"CADisableMinimumFrameDurationOnPhone"]) return v;
    if (self != [NSBundle mainBundle]) return v;     // 只改主 bundle
    return JBProMotionNeeded() ? @YES : v;
}

- (NSDictionary *)infoDictionary {
    NSDictionary *d = %orig;
    if (![d isKindOfClass:[NSDictionary class]]) return d;
    if ([d objectForKey:@"CADisableMinimumFrameDurationOnPhone"]) return d;
    if (self != [NSBundle mainBundle]) return d;
    if (!JBProMotionNeeded()) return d;

    static char kBoostKey;
    NSDictionary *cached = objc_getAssociatedObject(self, &kBoostKey);
    if ([cached isKindOfClass:[NSDictionary class]] && cached.count == d.count + 1) return cached;

    NSMutableDictionary *m = [d mutableCopy];
    m[@"CADisableMinimumFrameDurationOnPhone"] = @YES;
    NSDictionary *out = [m copy];
    objc_setAssociatedObject(self, &kBoostKey, out, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return out;
}
%end

%hook CADisplayLink
- (void)setPreferredFrameRateRange:(CAFrameRateRange)range {
    NSInteger fps = JB120Target();
    if (fps > 0) {
        float f = (float)fps;
        // 只处理原本就要高刷的请求：24/30 帧的视频硬抬 120 会抖还费电
        if (range.maximum >= 60.0f || range.preferred >= 60.0f) {
            if (gDisableProMotion) {
                range = CAFrameRateRangeMake(f, f, f);
            } else {
                if (range.preferred < f) range.preferred = f;
                if (range.maximum < f) range.maximum = f;
                if (range.minimum > f) range.minimum = f;
            }
        }
    }
    %orig(range);
}

- (void)setPreferredFramesPerSecond:(NSInteger)fps {
    NSInteger target = JB120Target();
    if (target > 0 && target > fps && fps >= 60) fps = target;
    %orig(fps);
}
%end

#pragma mark - 入口

%ctor {
    @autoreleasepool {
        NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"";
        gBundleID = bid;
        gIsSpringBoard = [bid isEqualToString:@"com.apple.springboard"];
        gIsPrefsApp = [bid isEqualToString:@"com.apple.Preferences"];
        gCanWriteLog = (access("/var/mobile/Library", W_OK) == 0);

        JBLoadPrefs();
        gTicker = [[JBThermalTicker alloc] init];

        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, JBConfigChanged,
            CFSTR("com.jibo.thermal120/prefsChanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, JBThermalPressureChanged,
            CFSTR("com.apple.system.thermalpressurelevel"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);

        if (gIsSpringBoard) {
            JBSelfProtectBootCheck();
            JBLog([NSString stringWithFormat:@"ctor interval=%.1f delay=%d log=%d v=0.2.6",
                   gInterval, (int)gStartDelay, (int)gCanWriteLog]);
            if (gStartDelay) {
                [gTicker performSelectorOnMainThread:@selector(startDelayed) withObject:nil waitUntilDone:NO];
            } else {
                [gTicker performSelectorOnMainThread:@selector(startNow) withObject:nil waitUntilDone:NO];
            }
        } else {
            // %ctor 在 dyld init，本身已在主线程：直接注册，绝不调 dispatch_get_main_queue
            gAppObserver = [[JBAppObserver alloc] init];
            @try {
                NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
                [nc addObserver:gAppObserver selector:@selector(onBackground)
                           name:UIApplicationDidEnterBackgroundNotification object:nil];
                [nc addObserver:gAppObserver selector:@selector(onForeground)
                           name:UIApplicationWillEnterForegroundNotification object:nil];
                [nc addObserver:gAppObserver selector:@selector(onPower)
                           name:@"NSProcessInfoPowerStateDidChangeNotification" object:nil];
            } @catch (NSException *e) {}
        }
    }
}

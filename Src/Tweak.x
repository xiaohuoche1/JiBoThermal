#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static NSString *const kDomain = @"com.jibo.thermal120";
static BOOL gEnabled = YES, gLockBrightness = YES, gLock120 = YES, gDisableAutoBrightness = YES;
static CGFloat gBrightness = 1.0;
static NSInteger gTargetFPS = 120;
static BOOL g120Global = YES;
static NSSet<NSString *> *g120Apps = nil;
static BOOL JB120Active(void) {
    if (!gEnabled || !gLock120) return NO;
    if (g120Global) return YES;
    return [g120Apps containsObject:[NSBundle mainBundle].bundleIdentifier ?: @""];
}
static BOOL gIsSpringBoard = NO;
static BOOL gSpoofThermal = YES;
static BOOL gDirectBacklight = YES;
static void JBDirectBacklight(CGFloat level);

static void JBLoadPrefs(void) {
    CFPreferencesAppSynchronize((CFStringRef)kDomain);
    NSDictionary *p = CFBridgingRelease(CFPreferencesCopyMultiple(NULL, (CFStringRef)kDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    gEnabled = p[@"enabled"] ? [p[@"enabled"] boolValue] : YES;
    gLockBrightness = p[@"lockBrightness"] ? [p[@"lockBrightness"] boolValue] : YES;
    gLock120 = p[@"lock120"] ? [p[@"lock120"] boolValue] : YES;
    gDisableAutoBrightness = p[@"disableAutoBrightness"] ? [p[@"disableAutoBrightness"] boolValue] : YES;
    gBrightness = p[@"brightness"] ? [p[@"brightness"] floatValue] : 1.0;
    gTargetFPS = p[@"targetFPS"] ? [p[@"targetFPS"] integerValue] : 120;
    g120Global = p[@"lock120Global"] ? [p[@"lock120Global"] boolValue] : YES;
    g120Apps = [NSSet setWithArray:p[@"lock120Apps"] ?: @[]];
    gSpoofThermal = p[@"spoofThermal"] ? [p[@"spoofThermal"] boolValue] : YES;
    gDirectBacklight = p[@"directBacklight"] ? [p[@"directBacklight"] boolValue] : YES;
}

// 关自动亮度：BrightnessSystemClient 私有接口，找不到就跳过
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

static void JBApplyBrightness(void) {
    if (!gIsSpringBoard || !gEnabled || !gLockBrightness) return;
    if (gDisableAutoBrightness) JBSetAutoBrightness(NO);
    UIScreen *screen = [UIScreen mainScreen];
    if (fabs(screen.brightness - gBrightness) > 0.01) screen.brightness = gBrightness;
    JBDirectBacklight(gBrightness);
}

// 户外发热系统会压亮度：定时把亮度拉回锁定值
%hook UIScreen
- (void)setBrightness:(CGFloat)brightness {
    if (gIsSpringBoard && gEnabled && gLockBrightness) brightness = gBrightness;
    %orig(brightness);
}
- (NSInteger)maximumFramesPerSecond {
    NSInteger orig = %orig;
    if (JB120Active() && orig >= 120) return 120;
    return orig;
}
%end

// 锁刷新率：所有 CADisplayLink 请求目标帧率区间
%hook CADisplayLink
- (void)setPreferredFrameRateRange:(CAFrameRateRange)range {
    if (JB120Active()) {
        range.minimum = MIN((float)gTargetFPS, 120.0f);
        range.maximum = 120.0f;
        range.preferred = (float)gTargetFPS;
    }
    %orig(range);
}
- (void)setPreferredFramesPerSecond:(NSInteger)fps {
    if (JB120Active()) fps = gTargetFPS;
    %orig(fps);
}
%end

static void JBPrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    JBLoadPrefs(); JBApplyBrightness();
}

%ctor {
    gIsSpringBoard = [[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.springboard"];
    JBLoadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, JBPrefsChanged,
        CFSTR("com.jibo.thermal120/prefsChanged"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    if (gIsSpringBoard) {
        dispatch_async(dispatch_get_main_queue(), ^{
            JBApplyBrightness();
            [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) { JBApplyBrightness(); }];
        });
    }
}

// ---------- v0.2 温控真锁：骗温度状态 + 直写背光 ----------
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>

// 系统和应用读到的温度状态永远"正常"，发热压亮度/降帧的判断就不触发
%hook NSProcessInfo
- (NSProcessInfoThermalState)thermalState {
    if (gEnabled && gLockBrightness && gSpoofThermal) return NSProcessInfoThermalStateNominal;
    return %orig;
}
%end

// 直写背光驱动，绕过系统亮度上限（含发热上限）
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

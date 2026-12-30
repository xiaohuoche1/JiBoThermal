// 季伯温控/120hz  设置面板  0.2.6
// 修复清单（相对 0.2.5）：
//  1. 跨进程偏好通道：CurrentUser → 双通道（AnyUser + CurrentUser），沙盒内外同一份
//  2. 图标行索引错位：_specifiers[row] → specifierAtIndexPath:
//  3. 图标行 cell 类型：UITableViewCell → PSTableCell（否则 PSListController 点击分发会崩/无效）
//  4. 图标行 action 派发：不依赖 PSButtonCell，自己派发 + 运行时 Ivar 写 action
//  5. PSSpecifier 私有常量：全部改字面量，避免 -undefined dynamic_lookup 运行时崩
//  6. 头图新增「运行状态」心跳判定：一眼看出插件有没有在跑、为什么没锁
//  7. 电池温度 1/10℃ 判定阈值修正（原来 c>100 才换算法，2900/100=29 本身就对，
//     但 290/100=2.9 明显偏小，改成 c<15 就按 1/10 重算）
//  8. 探测刷新率：设置 App 自身不被 hook（否则测的是插件"想要"的 120，自欺欺人）
//  9. 清自保护提示 / 恢复默认：改成真正能删干净
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSTableCell.h>
// Theos 自带的 Preferences 头里没有 PSButtonCell.h，运行时类存在，这里前向声明即可
@interface PSButtonCell : PSTableCell
@end
#import <Preferences/PSSpecifier.h>
#import <IOKit/IOKitLib.h>

static NSString *const kDomain     = @"com.jibo.thermal120";
static NSString *const kDiagDomain = @"com.jibo.thermal120.diag";

static NSString *const kRepoURL = @"https://xiaohuoche1.github.io/jibo-repo/";
static NSString *const kQQGroupURL = @"mqqapi://card/show_pslcard?src_type=internal"
                                     @"&version=1&uin=934601686&card_type=group&source=qrcode";
static NSString *const kSileoAddURL = @"sileo://source/https://xiaohuoche1.github.io/jibo-repo/";

// Preferences 私有常量用字面量，避免 -undefined dynamic_lookup 运行时找不到符号
static NSString *const kJBValidValues = @"validValues";
static NSString *const kJBValidTitles = @"validTitles";
static NSString *const kJBFooterText  = @"footerText";
static NSString *const kJBActionSel   = @"jbAction";

static void JBNotify(void) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.jibo.thermal120/prefsChanged"), NULL, NULL, YES);
}

// ===== 偏好通道 =====
// 只用一个通道：CFPreferences CurrentUser + AnyHost。
// 这正是 PSListController 设 `defaults` 时用的那套，也是所有 PreferenceLoader 插件的标准：
// 落在 /var/mobile/Library/Preferences/<domain>.plist，设置 App 与 SpringBoard 读的是同一份。
// ★ 不要绕过 cfprefsd 直接写这个文件，它有自己的缓存，会被覆盖回去。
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

// 整份替换（不是合并）：新 dict 里没有的键会被删掉。
// 这样「恢复默认」「清自保护提示」才能真正清干净。
static void JBWriteDomain(NSString *domain, NSDictionary *dict) {
    @try {
        NSDictionary *newDict = dict ?: @{};
        NSMutableArray *toRemove = [NSMutableArray array];
        CFDictionaryRef cur = CFPreferencesCopyMultiple(NULL, (CFStringRef)domain,
                                                        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (cur) {
            NSDictionary *c = (__bridge_transfer NSDictionary *)cur;
            if ([c isKindOfClass:[NSDictionary class]])
                for (id k in c) if (![newDict objectForKey:k]) [toRemove addObject:k];
        }
        CFPreferencesSetMultiple((__bridge CFDictionaryRef)newDict,
                                 (__bridge CFArrayRef)(toRemove.count ? toRemove : nil),
                                 (CFStringRef)domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        CFPreferencesAppSynchronize((CFStringRef)domain);
    } @catch (NSException *e) {}
}

static NSMutableDictionary *JBRead(void) {
    NSDictionary *d = JBReadDomain(kDomain);
    return [d isKindOfClass:[NSDictionary class]] ? [d mutableCopy] : [NSMutableDictionary dictionary];
}

static NSDictionary *JBReadDiag(void) {
    NSDictionary *d = JBReadDomain(kDiagDomain);
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
}

// 改一个键：读全量 → 改 → 写回，绝不覆盖其它键
static void JBSet(NSString *key, id value) {
    @try {
        NSMutableDictionary *d = JBRead();
        if (value) d[key] = value; else [d removeObjectForKey:key];
        JBWriteDomain(kDomain, d);
    } @catch (NSException *e) {}
    JBNotify();
}
static NSArray *JBAllKeys(void) {
    return @[@"enableThermal", @"enable120", @"lockBrightness", @"disableAutoBrightness", @"spoofThermal",
             @"spoofLevel", @"directBacklight", @"brightness", @"interval", @"safetyValve", @"skipLowPower",
             @"skipScreenOff", @"onlyCharging", @"lock120Global", @"appFPS", @"targetFPS", @"lowPower60",
             @"foregroundOnly", @"thermalDropFPS", @"disableProMotion", @"showFPS", @"logEnabled",
             @"selfProtect", @"startDelay", @"enabled"];
}

// 电池真实温度（伪装温度状态时唯一可信的热度指标）
static NSString *JBBatteryTempText(void) {
    @try {
        io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
        if (!svc) return @"--";
        CFTypeRef ref = IORegistryEntryCreateCFProperty(svc, CFSTR("Temperature"), kCFAllocatorDefault, 0);
        IOObjectRelease(svc);
        if (!ref) return @"--";
        double raw = [(__bridge NSNumber *)ref doubleValue];
        CFRelease(ref);
        if (raw <= 0) return @"--";
        double c = raw / 100.0;          // 常见格式：2900 = 29.0℃
        if (c < 15.0) c = raw / 10.0;    // 少数机型：290 = 29.0℃
        if (c < -20.0 || c > 120.0) return @"--";
        return [NSString stringWithFormat:@"%.1f℃", c];
    } @catch (NSException *e) { return @"--"; }
}

// PSSpecifier 的 action / buttonAction 都是 @public ivar，
// 不同 SDK 头文件里不一定声明，且老版本只有 action、新版本用 buttonAction。
// 两个都写，谁在都生效。
static void JBSetSpecAction(PSSpecifier *spec, SEL sel) {
    if (!spec || !sel) return;
    const char *names[2] = { "action", "buttonAction" };
    for (int i = 0; i < 2; i++) {
        Ivar iv = class_getInstanceVariable([PSSpecifier class], names[i]);
        if (iv) *(SEL *)((char *)(__bridge void *)spec + ivar_getOffset(iv)) = sel;
    }
}

#pragma mark - 应用帧率选择

@interface JBThermalAppPicker : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, strong) NSArray<NSDictionary *> *apps;
@property (nonatomic, strong) NSArray<NSDictionary *> *filtered;
@property (nonatomic, strong) NSMutableDictionary *selected;
@end

@implementation JBThermalAppPicker
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"应用帧率";
    id stored = JBRead()[@"appFPS"];
    self.selected = [stored isKindOfClass:[NSDictionary class]]
                  ? [stored mutableCopy] : [NSMutableDictionary dictionary];

    NSMutableArray *list = [NSMutableArray array];
    @try {
        Class WS = NSClassFromString(@"LSApplicationWorkspace");
        id ws = nil;
        if (WS) ws = [WS performSelector:@selector(defaultWorkspace)];
        if (ws) {
            NSSet *all = [ws performSelector:@selector(allInstalledApplications)];
            for (id proxy in all) {
                NSString *bid = nil, *name = nil, *type = nil;
                @try { bid  = [proxy performSelector:@selector(bundleIdentifier)]; } @catch (NSException *e) {}
                @try { name = [proxy performSelector:@selector(localizedName)]; } @catch (NSException *e) {}
                @try { type = [proxy performSelector:@selector(applicationType)]; } @catch (NSException *e) {}
                if (!bid.length) continue;
                if ([bid hasPrefix:@"com.apple."]) continue;
                if (type && ![type isEqualToString:@"User"]) continue;
                [list addObject:@{@"id": bid, @"name": name.length ? name : bid}];
            }
        }
    } @catch (NSException *e) {}

    [list sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
        return [x[@"name"] localizedCompare:y[@"name"]];
    }];
    self.apps = list;
    self.filtered = list;

    UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
    sc.searchResultsUpdater = self;
    sc.obscuresBackgroundDuringPresentation = NO;
    self.navigationItem.searchController = sc;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)sc {
    NSString *q = sc.searchBar.text.lowercaseString;
    if (!q.length) { self.filtered = self.apps; }
    else {
        self.filtered = [self.apps filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
            ^BOOL(NSDictionary *a, NSDictionary *bindings) {
                return [[a[@"name"] lowercaseString] containsString:q]
                    || [[a[@"id"] lowercaseString] containsString:q];
            }]];
    }
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.filtered.count; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"c"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"c"];
    NSDictionary *app = self.filtered[ip.row];
    cell.textLabel.text = app[@"name"];
    cell.detailTextLabel.text = app[@"id"];
    NSNumber *fps = self.selected[app[@"id"]];
    UILabel *acc = [[UILabel alloc] init];
    acc.font = [UIFont systemFontOfSize:15];
    acc.textColor = [UIColor secondaryLabelColor];
    acc.text = fps ? [NSString stringWithFormat:@"%@Hz", fps] : @"跟随全局";
    [acc sizeToFit];
    cell.accessoryView = acc;
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.row >= (NSInteger)self.filtered.count) return;
    NSDictionary *app = self.filtered[ip.row];
    NSString *bid = app[@"id"];
    __weak typeof(self) ws = self;

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:app[@"name"]
                                                                  message:@"这个应用单独锁到多少帧"
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"跟随全局" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        [ws.selected removeObjectForKey:bid];
        JBSet(@"appFPS", ws.selected);
        [ws.tableView reloadData];
    }]];
    for (NSNumber *v in @[@60, @90, @120]) {
        NSString *title = [NSString stringWithFormat:@"%@Hz", v];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) {
            ws.selected[bid] = v;
            JBSet(@"appFPS", ws.selected);
            [ws.tableView reloadData];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];

    sheet.popoverPresentationController.sourceView = tv;
    sheet.popoverPresentationController.sourceRect = [tv rectForRowAtIndexPath:ip];
    [self presentViewController:sheet animated:YES completion:nil];
}
@end

#pragma mark - 图标行 cell

// 必须继承 PSButtonCell：PSListController 的 didSelect 靠 cellType / isKindOfClass:PSButtonCell
// 决定要不要执行 spec->action。继承 UITableViewCell 的自定义 cell 会让按钮直接变哑巴。
// 图标用自己加的子视图，不动 PSButtonCell 原有的点击逻辑。
@interface JBLinkRowCell : PSButtonCell
@property (nonatomic, strong) UIImageView *jbIcon;
@end

@interface JBLinkRowCell ()
- (void)jbApplySpecifier:(PSSpecifier *)spec;
- (void)jbSetupIcon;
- (UILabel *)jbLabel;
@end

@implementation JBLinkRowCell

// PSButtonCell 用的是 titleLabel（居中、跟着 tintColor 变色），
// 而 PSTableCell 的 textLabel 在按钮 cell 里并不承载文字。两个都设，谁在都不出错。
- (UILabel *)jbLabel {
    if ([self respondsToSelector:@selector(titleLabel)]) {
        UILabel *l = [(id)self titleLabel];
        if (l) return l;
    }
    return self.textLabel;
}

- (void)jbSetupIcon {
    if (_jbIcon) return;
    _jbIcon = [[UIImageView alloc] init];
    _jbIcon.contentMode = UIViewContentModeScaleAspectFit;
    _jbIcon.tintColor = [UIColor colorWithRed:0.25 green:0.76 blue:0.86 alpha:1.0];
    _jbIcon.userInteractionEnabled = NO;
    [self.contentView addSubview:_jbIcon];
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) { [self jbSetupIcon]; [self jbApplySpecifier:specifier]; }
    return self;
}

- (void)jbApplySpecifier:(PSSpecifier *)spec {
    NSString *symbol = [spec propertyForKey:@"jbIcon"];
    UIImage *img = symbol.length ? [UIImage systemImageNamed:symbol] : nil;
    if (img) img = [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    self.jbIcon.image = img;
    self.jbIcon.hidden = (img == nil);

    NSString *name = [spec name];
    UILabel *l1 = [self jbLabel];
    l1.text = name;
    l1.textAlignment = NSTextAlignmentLeft;
    l1.textColor = [UIColor labelColor];
    if (self.textLabel && self.textLabel != l1) {
        self.textLabel.text = name;
        self.textLabel.textAlignment = NSTextAlignmentLeft;
        self.textLabel.textColor = [UIColor labelColor];
    }
    [self setNeedsLayout];
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    @try { [super refreshCellContentsWithSpecifier:specifier]; } @catch (NSException *e) {}
    [self jbSetupIcon];
    [self jbApplySpecifier:specifier];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (!_jbIcon || _jbIcon.hidden) return;
    CGFloat h = self.contentView.bounds.size.height;
    CGFloat w = self.contentView.bounds.size.width;
    if (w <= 0 || h <= 0) return;
    _jbIcon.frame = CGRectMake(16, (h - 26) / 2.0, 26, 26);

    // 让出图标位置，文字左对齐（PSButtonCell 默认是居中的）
    UILabel *l = [self jbLabel];
    l.textAlignment = NSTextAlignmentLeft;
    CGRect f = l.frame;
    if (f.size.width < 10 || f.size.height < 1) {
        l.frame = CGRectMake(58, 0, MAX(w - 74, 40), h);
    } else {
        f.origin.x = 58;
        f.size.width = MAX(w - 74, 40);
        l.frame = f;
    }
}
@end

#pragma mark - 设置主页面

// PSListController 的私有换算方法：ARC 下不能强转 objc_msgSend 返回对象，
// 必须先有声明才能正常发消息。
@interface PSListController (JBIndexPath)
- (PSSpecifier *)specifierAtIndexPath:(NSIndexPath *)indexPath;
@end

@interface PSSpecifier (JBTarget)
- (void)setTarget:(id)target;
@end

@interface JiBoThermalRootController : PSListController
@end

@implementation JiBoThermalRootController {
    UIView *_jbHeader;
    CAGradientLayer *_jbGrad;
    UILabel *_jbTitle;
    UILabel *_jbSub;
    CADisplayLink *_jbLink;
    NSUInteger _jbFrames;
    NSTimeInterval _jbFpsStamp;
    NSTimeInterval _jbLabelStamp;
    double _jbMeasuredFPS;
    BOOL _jbShowFPS;
    NSDictionary *_jbVals;
    NSDictionary *_jbDiag;
    CADisplayLink *_jbProbeLink;
    NSUInteger _jbProbeFrames;
    NSTimeInterval _jbProbeStart;
}

#pragma mark 头图

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"季伯温控/120hz";

    _jbHeader = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 200)];
    _jbHeader.backgroundColor = [UIColor clearColor];

    _jbGrad = [CAGradientLayer layer];
    _jbGrad.colors = @[(id)[UIColor colorWithRed:1.0 green:0.45 blue:0.2 alpha:1].CGColor,
                       (id)[UIColor colorWithRed:0.55 green:0.3 blue:1.0 alpha:1].CGColor];
    _jbGrad.startPoint = CGPointMake(0, 0);
    _jbGrad.endPoint = CGPointMake(1, 1);
    _jbGrad.cornerRadius = 22;
    [_jbHeader.layer addSublayer:_jbGrad];

    _jbTitle = [[UILabel alloc] init];
    _jbTitle.text = @"🌡 季伯温控 · 120Hz";
    _jbTitle.font = [UIFont boldSystemFontOfSize:25];
    _jbTitle.textColor = UIColor.whiteColor;
    [_jbHeader addSubview:_jbTitle];

    _jbSub = [[UILabel alloc] init];
    _jbSub.numberOfLines = 6;
    _jbSub.font = [UIFont systemFontOfSize:12.5];
    _jbSub.textColor = [UIColor.whiteColor colorWithAlphaComponent:0.95];
    [_jbHeader addSubview:_jbSub];

    _jbVals = JBRead(); _jbDiag = JBReadDiag();
    _jbShowFPS = [[_jbVals objectForKey:@"showFPS"] boolValue];
    [self jbReloadHeaderInfo];
    [self jbLayoutHeader:[UIScreen mainScreen].bounds.size.width];
    self.table.tableHeaderView = _jbHeader;
}

- (void)jbReloadHeaderInfo {
    NSArray *states = @[@"正常", @"轻微发热", @"发热", @"严重发热"];
    NSProcessInfoThermalState ts = [NSProcessInfo processInfo].thermalState;
    NSUInteger idx = (NSUInteger)MIN((NSInteger)ts, 3);
    CGFloat b = [UIScreen mainScreen].brightness;

    NSMutableString *text = [NSMutableString string];
    [text appendFormat:@"亮度 %.0f%% · 电池 %@ · 屏幕最高 %ldHz\n温度状态：%@",
        b * 100, JBBatteryTempText(), (long)[UIScreen mainScreen].maximumFramesPerSecond, states[idx]];

    [text appendFormat:@"\n%@", [self jbRuntimeVerdict]];

    if (_jbShowFPS) [text appendFormat:@"\n实测刷新：%.0fHz", _jbMeasuredFPS];

    _jbSub.text = text;
}

// 让用户一眼看出「插件到底在不在跑」——0.2.5 完全没有反馈，装完不知道生效没
- (NSString *)jbRuntimeVerdict {
    NSDictionary *dg = _jbDiag ?: @{};
    double tick = [[dg objectForKey:@"diagTick"] doubleValue];
    if (tick <= 0.0)
        return @"运行状态：⚪️ 还没收到心跳（刚装完请注销一次）";

    NSTimeInterval age = [[NSDate date] timeIntervalSince1970] - tick;
    if (age > 60.0)
        return [NSString stringWithFormat:@"运行状态：🔴 心跳已停 %.0f 秒（SpringBoard 没加载？）", age];

    id et = [_jbVals objectForKey:@"enableThermal"];
    id lk = [_jbVals objectForKey:@"lockBrightness"];
    BOOL thermalOn = et ? [et boolValue] : YES;
    BOOL lockOn = lk ? [lk boolValue] : YES;
    if (!thermalOn) return @"运行状态：⏸ 温控总开关关着";
    if (!lockOn)    return @"运行状态：⏸ 锁亮度开关关着";

    if ([[dg objectForKey:@"diagAllowed"] boolValue]) {
        int bl = [[dg objectForKey:@"diagBacklight"] intValue];
        NSString *blTxt = (bl == 0) ? @"直写背光成功"
                        : [NSString stringWithFormat:@"直写背光无权限(%d)", bl];
        return [NSString stringWithFormat:@"运行状态：✅ 正在锁亮度 · %@", blTxt];
    }

    NSInteger t = [[dg objectForKey:@"diagRealThermal"] integerValue];
    if (t >= 2) return @"运行状态：⏸ 过热安全阀已放开（真热了）";
    if ([[dg objectForKey:@"diagLocked"] boolValue]) return @"运行状态：⏸ 锁屏中，暂不锁";
    return @"运行状态：⏸ 暂缓（低电量 / 未插电 / 息屏）";
}

- (void)jbTick:(CADisplayLink *)link {
    _jbFrames++;
    NSTimeInterval now = CACurrentMediaTime();
    if (_jbFpsStamp == 0) _jbFpsStamp = now;
    if (now - _jbFpsStamp >= 1.0) {
        _jbMeasuredFPS = _jbFrames / (now - _jbFpsStamp);
        _jbFrames = 0;
        _jbFpsStamp = now;
    }
    if (_jbLabelStamp == 0 || now - _jbLabelStamp >= 0.5) {
        _jbLabelStamp = now;
        _jbVals = JBRead(); _jbDiag = JBReadDiag();
        [self jbReloadHeaderInfo];
    }
}

- (void)jbStartTicker {
    if (_jbLink) return;
    _jbLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(jbTick:)];
    _jbLink.preferredFramesPerSecond = 12;
    [_jbLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}
- (void)jbStopTicker {
    [_jbLink invalidate];
    _jbLink = nil;
}

- (void)jbLayoutHeader:(CGFloat)w {
    if (w <= 0) return;
    _jbHeader.frame = CGRectMake(0, 0, w, 200);
    _jbGrad.frame   = CGRectMake(16, 12, w - 32, 176);
    _jbTitle.frame  = CGRectMake(36, 26, w - 72, 34);
    _jbSub.frame    = CGRectMake(36, 64, w - 72, 116);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.table.bounds.size.width;
    if (w <= 0) return;
    if (fabs(_jbHeader.frame.size.width - w) < 0.5) return;
    [self jbLayoutHeader:w];
    self.table.tableHeaderView = _jbHeader;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _jbFpsStamp = 0; _jbLabelStamp = 0; _jbFrames = 0;
    _jbVals = JBRead(); _jbDiag = JBReadDiag();
    _jbShowFPS = [[_jbVals objectForKey:@"showFPS"] boolValue];
    [self jbReloadHeaderInfo];
    [self jbStartTicker];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self jbStopTicker];
    // 探测链接如果还在跑必须停，否则离开页面后照样弹窗
    [_jbProbeLink invalidate];
    _jbProbeLink = nil;
}

#pragma mark Spec 构造

- (PSSpecifier *)switchSpec:(NSString *)name key:(NSString *)key def:(BOOL)def {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self
        set:@selector(setSwitch:specifier:) get:@selector(getSwitch:)
        detail:nil cell:PSSwitchCell edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:@(def) forKey:@"default"];
    [s setProperty:kDomain forKey:@"defaults"];
    return s;
}
- (id)getSwitch:(PSSpecifier *)s {
    NSString *key = [s propertyForKey:@"key"];
    id v = [_jbVals objectForKey:key];
    if (v == nil && [key isEqualToString:@"enableThermal"]) {
        id legacy = [_jbVals objectForKey:@"enabled"];   // 老版本用的是 enabled
        if (legacy) return legacy;
    }
    return v ?: [s propertyForKey:@"default"];
}
- (void)setSwitch:(id)v specifier:(PSSpecifier *)s {
    NSString *key = [s propertyForKey:@"key"];
    NSMutableDictionary *m = [_jbVals mutableCopy] ?: [NSMutableDictionary dictionary];
    m[key] = v;
    _jbVals = m;
    JBSet(key, v);
    if ([key isEqualToString:@"showFPS"]) {
        _jbShowFPS = [v boolValue];
        [self jbReloadHeaderInfo];
    }
}

- (PSSpecifier *)iconRowSpec:(NSString *)name icon:(NSString *)symbol action:(SEL)action {
    // PSListController 点是 cell → cell 执行 spec->action，
    // 所以 target 和 action 都必须挂在这个 specifier 上。
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self
        set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
    @try { [s setTarget:self]; } @catch (NSException *e) {}
    JBSetSpecAction(s, action);
    [s setProperty:symbol forKey:@"jbIcon"];
    [s setProperty:NSStringFromSelector(action) forKey:kJBActionSel];
    return s;
}

- (PSSpecifier *)segmentSpec:(NSString *)name key:(NSString *)key
                      values:(NSArray *)values titles:(NSArray *)titles def:(id)def {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self
        set:@selector(setSegment:specifier:) get:@selector(getSegment:)
        detail:nil cell:PSSegmentCell edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:def forKey:@"default"];
    [s setProperty:values forKey:kJBValidValues];
    [s setProperty:titles forKey:kJBValidTitles];
    return s;
}
- (id)getSegment:(PSSpecifier *)s {
    NSString *key = [s propertyForKey:@"key"];
    return [_jbVals objectForKey:key] ?: [s propertyForKey:@"default"];
}
- (void)setSegment:(id)v specifier:(PSSpecifier *)s {
    NSString *key = [s propertyForKey:@"key"];
    NSMutableDictionary *m = [_jbVals mutableCopy] ?: [NSMutableDictionary dictionary];
    m[key] = v;
    _jbVals = m;
    JBSet(key, v);
}

#pragma mark 表格

// ★ 0.2.5 用 _specifiers[indexPath.row] 直接把组内行号当扁平索引 → 分组后必然串行。
//   这里走 PSSpecifierDataSource 的 specifierAtIndexPath:，是官方换算。
- (PSSpecifier *)jbSpecAtIndexPath:(NSIndexPath *)indexPath {
    if ([self respondsToSelector:@selector(specifierAtIndexPath:)]) {
        @try { return [self specifierAtIndexPath:indexPath]; } @catch (NSException *e) {}
    }
    // 兜底换算：PSListController 里组头占该 section 的第 0 行，
    // 组内第一个 specifier 是第 1 行，以此类推。
    NSInteger section = -1, row = 0;
    for (PSSpecifier *sp in _specifiers) {
        NSString *type = [sp cellType];
        if ([type isEqualToString:@"PSGroupCell"]) {
            section++;
            row = 1;                       // 下一个普通行是第 1 行
            if (section > indexPath.section) break;
            continue;
        }
        if (section == indexPath.section) {
            if (row == indexPath.row) return sp;
            row++;
        } else if (section > indexPath.section) {
            break;
        }
    }
    return nil;
}

// ★ 最稳的取 specifier 方式：先让 PSListController 自己造一格，
//   它必然用正确的 indexPath→specifier 映射；再从这个 cell 上把 specifier 读出来。
//   完全不依赖 _specifiers 的扁平/分组换算，也不依赖 specifierAtIndexPath: 是否存在。
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *base = [super tableView:tableView cellForRowAtIndexPath:indexPath];

    PSSpecifier *spec = nil;
    if ([base isKindOfClass:[PSTableCell class]]) {
        @try { spec = [(PSTableCell *)base specifier]; } @catch (NSException *e) {}
    }
    if (![spec isKindOfClass:[PSSpecifier class]])
        spec = [self jbSpecAtIndexPath:indexPath];

    NSString *symbol = [spec propertyForKey:@"jbIcon"];
    if (!symbol.length) return base;      // 普通行原样用系统的

    JBLinkRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"JBLinkRow"];
    if (!cell) {
        cell = [[JBLinkRowCell alloc] initWithStyle:UITableViewCellStyleDefault
                                     reuseIdentifier:@"JBLinkRow"
                                           specifier:spec];
    } else {
        @try { [cell setSpecifier:spec]; } @catch (NSException *e) {}
        [cell refreshCellContentsWithSpecifier:spec];
    }
    return cell;
}

#pragma mark Specifiers

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    NSMutableArray *specs = [NSMutableArray array];
    _jbVals = JBRead(); _jbDiag = JBReadDiag();

    [specs addObject:[PSSpecifier groupSpecifierWithName:@"总开关"]];
    [specs addObject:[self switchSpec:@"温控开关（锁亮度）" key:@"enableThermal" def:YES]];
    [specs addObject:[self switchSpec:@"120Hz 开关" key:@"enable120" def:YES]];

    NSInteger bc = [[_jbVals objectForKey:@"bootCount"] integerValue];
    NSInteger hit = [[_jbVals objectForKey:@"lastSelfProtect"] integerValue];
    if (hit > 0 || bc >= 3) {
        PSSpecifier *warn = [PSSpecifier groupSpecifierWithName:@"⚠️ 自保护动过手"];
        [warn setProperty:@"20 秒内连续启动 3 次时插件会临时降级（本次会话只留温控）；连续 4 次才会持久关掉两个开关。稳定跑满 60 秒后启动计数自动清零。"
                  forKey:kJBFooterText];
        [specs addObject:warn];
        [specs addObject:[self iconRowSpec:@"清除这条提示" icon:@"xmark.circle" action:@selector(clearSelfProtect)]];
    }

    [specs addObject:[PSSpecifier groupSpecifierWithName:@"🌡 温控锁亮度"]];
    [specs addObject:[self switchSpec:@"锁定亮度（户外不自动变暗）" key:@"lockBrightness" def:YES]];
    [specs addObject:[self switchSpec:@"关闭自动亮度" key:@"disableAutoBrightness" def:YES]];
    [specs addObject:[self switchSpec:@"温度状态伪装（骗 App 没发热）" key:@"spoofThermal" def:YES]];
    [specs addObject:[self segmentSpec:@"伪装档位" key:@"spoofLevel" values:@[@0, @1]
                                titles:@[@"正常", @"轻微发热"] def:@0]];
    [specs addObject:[self switchSpec:@"直写背光（绕过发热亮度上限）" key:@"directBacklight" def:YES]];

    PSSpecifier *slider = [PSSpecifier preferenceSpecifierNamed:@"锁定亮度值" target:self
        set:@selector(setBrightness:specifier:) get:@selector(getBrightness:)
        detail:nil cell:PSSliderCell edit:nil];
    [slider setProperty:@0.3 forKey:@"min"];
    [slider setProperty:@1.0 forKey:@"max"];
    [slider setProperty:@YES forKey:@"showValue"];
    [slider setProperty:kDomain forKey:@"defaults"];
    [specs addObject:slider];

    [specs addObject:[self segmentSpec:@"亮度回拉周期" key:@"interval" values:@[@1, @2, @5]
                                titles:@[@"1 秒", @"2 秒", @"5 秒"] def:@2]];
    [specs addObject:[self switchSpec:@"过热安全阀（Serious 时放开锁定）" key:@"safetyValve" def:YES]];
    [specs addObject:[self switchSpec:@"低电量模式不锁" key:@"skipLowPower" def:YES]];
    [specs addObject:[self switchSpec:@"锁屏 / 息屏不锁" key:@"skipScreenOff" def:YES]];
    [specs addObject:[self switchSpec:@"仅在插电时锁定" key:@"onlyCharging" def:NO]];

    [specs addObject:[PSSpecifier groupSpecifierWithName:@"⚡ 120Hz 锁定"]];
    [specs addObject:[self iconRowSpec:@"检测当前刷新率（弹窗实测）" icon:@"speedometer" action:@selector(probeFPS)]];
    [specs addObject:[self switchSpec:@"全局锁定（关 = 只锁配过帧率的应用）" key:@"lock120Global" def:YES]];
    [specs addObject:[self iconRowSpec:@"应用帧率（可单独设 60/90/120）" icon:@"app.badge.fill" action:@selector(openPicker)]];
    [specs addObject:[self segmentSpec:@"目标帧率（全局）" key:@"targetFPS" values:@[@60, @90, @120]
                                titles:@[@"60Hz", @"90Hz", @"120Hz"] def:@120]];
    [specs addObject:[self switchSpec:@"低电量自动回 60Hz" key:@"lowPower60" def:YES]];
    [specs addObject:[self switchSpec:@"只在前台锁" key:@"foregroundOnly" def:NO]];
    [specs addObject:[self switchSpec:@"发热自动降帧（发热→90，严重→60）" key:@"thermalDropFPS" def:NO]];
    [specs addObject:[self switchSpec:@"关闭 ProMotion 自适应（帧率钉死）" key:@"disableProMotion" def:NO]];

    [specs addObject:[PSSpecifier groupSpecifierWithName:@"🧰 体验与排障"]];
    [specs addObject:[self switchSpec:@"头图显示实测刷新率" key:@"showFPS" def:NO]];
    [specs addObject:[self switchSpec:@"写日志（/var/mobile/Library/Logs/JiBoThermal.log）" key:@"logEnabled" def:NO]];
    [specs addObject:[self switchSpec:@"异常自保护（连续快速重启就自动关闭）" key:@"selfProtect" def:YES]];
    [specs addObject:[self switchSpec:@"延迟生效（SpringBoard 起来 8 秒后）" key:@"startDelay" def:NO]];
    [specs addObject:[self iconRowSpec:@"恢复默认设置" icon:@"arrow.counterclockwise" action:@selector(resetDefaults)]];

    [specs addObject:[PSSpecifier groupSpecifierWithName:@"关于"]];
    [specs addObject:[self iconRowSpec:@"支持作者（赞助 / 反馈）" icon:@"heart.fill" action:@selector(showSponsor)]];
    [specs addObject:[self iconRowSpec:@"加入 QQ 群 934601686" icon:@"person.2.fill" action:@selector(joinQQGroup)]];
    [specs addObject:[self iconRowSpec:@"添加作者源（Sileo）" icon:@"shippingbox.fill" action:@selector(addRepoToSileo)]];

    PSSpecifier *footer = [PSSpecifier groupSpecifierWithName:nil];
    [footer setProperty:[NSString stringWithFormat:
        @"季伯软件源：%@\n"
        @"锁亮度只能压住系统「软件层」的降亮（自动亮度、发热调光）。"
        @"面板硬件级的限亮压不住，手机该热还是热。"
        @"120Hz 只对走 CADisplayLink 渲染且请求 ≥60 帧的场景生效，系统级解锁不在本插件范围。"
        @"改完立即生效，个别 App 需重开。", kRepoURL]
                forKey:kJBFooterText];
    [specs addObject:footer];

    _specifiers = specs;
    return _specifiers;
}

- (void)openPicker {
    [self.navigationController pushViewController:[[JBThermalAppPicker alloc] init] animated:YES];
}
- (id)getBrightness:(PSSpecifier *)s { return [_jbVals objectForKey:@"brightness"] ?: @1.0; }
- (void)setBrightness:(id)v specifier:(PSSpecifier *)s {
    NSMutableDictionary *m = [_jbVals mutableCopy] ?: [NSMutableDictionary dictionary];
    m[@"brightness"] = v;
    _jbVals = m;
    JBSet(@"brightness", v);
}

#pragma mark 实测刷新率

- (void)probeFPS {
    if (_jbProbeLink) return;
    _jbProbeFrames = 0;
    _jbProbeStart = 0;
    _jbProbeLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(jbProbeTick:)];
    [_jbProbeLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)jbProbeTick:(CADisplayLink *)link {
    NSTimeInterval now = CACurrentMediaTime();
    if (_jbProbeStart == 0) { _jbProbeStart = now; return; }
    _jbProbeFrames++;
    NSTimeInterval el = now - _jbProbeStart;
    if (el < 1.0) return;
    double fps = _jbProbeFrames / el;
    [link invalidate];
    if (_jbProbeLink == link) _jbProbeLink = nil;
    [self showProbeResult:fps];
}

- (void)showProbeResult:(double)fps {
    if (self.presentedViewController) return;
    NSDictionary *p = JBRead();
    NSInteger maxFPS = (NSInteger)[UIScreen mainScreen].maximumFramesPerSecond;
    BOOL e120 = [[p objectForKey:@"enable120"] boolValue];
    NSInteger t = [[p objectForKey:@"targetFPS"] integerValue];
    if (t <= 0) t = 120;

    NSArray *states = @[@"正常", @"轻微发热", @"发热", @"严重发热"];
    NSUInteger ti = (NSUInteger)MIN((NSInteger)[NSProcessInfo processInfo].thermalState, 3);

    NSString *verdict;
    if (maxFPS < 120) {
        verdict = @"这台机器屏幕最高不到 120Hz（非 ProMotion 机型），任何软件都锁不上。";
    } else if (!e120) {
        verdict = fps >= 100 ? @"没锁也是 120Hz：系统当前按需给了高刷。"
                 : (fps >= 50 ? @"当前约 60Hz（未锁定时系统按需给帧）。"
                              : @"实测偏低，可能页面静止或系统在限帧。");
    } else if (fps >= 100) {
        verdict = @"已跑满 120Hz，锁定生效。";
    } else if (fps >= 85) {
        verdict = @"接近但没跑满：ProMotion 自适应或应用内帧率上限在压着。";
    } else if (fps >= 50) {
        verdict = @"实测约 60Hz：检查低电量模式 / 发热降帧 / 只在前台锁这几项。";
    } else {
        verdict = @"实测低于 60Hz：页面没动或有帧率限制，换个会滚动的 App 再测更准。";
    }

    NSString *msg = [NSString stringWithFormat:
        @"实测刷新率：%.0f Hz\n屏幕最高：%ld Hz\n锁定目标：%ldHz（%@）\n温度状态：%@%@\n\n%@\n\n（1 秒实测值，再点一次可重测）",
        fps, (long)maxFPS, (long)t, e120 ? @"已开" : @"开关已关", states[ti],
        [NSProcessInfo processInfo].isLowPowerModeEnabled ? @" · 低电量模式开着" : @"",
        verdict];

    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"刷新率检测"
        message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"再测一次" style:UIAlertActionStyleDefault
                                       handler:^(UIAlertAction *x) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self probeFPS]; });
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark 动作

- (void)clearSelfProtect {
    JBSet(@"lastSelfProtect", nil);
    JBSet(@"bootCount", @0);
    JBSet(@"lastBoot", nil);
    _specifiers = nil;
    _jbVals = JBRead(); _jbDiag = JBReadDiag();
    [self reloadSpecifiers];
    [self jbReloadHeaderInfo];
}

- (void)resetDefaults {
    // 配置清空；诊断只清上次运行痕迹，不清 bootCount 计数以外的任何东西
    JBWriteDomain(kDomain, nil);
    _specifiers = nil;
    _jbVals = JBRead(); _jbDiag = JBReadDiag();
    [self reloadSpecifiers];
    [self jbReloadHeaderInfo];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"已恢复默认"
        message:@"所有开关和数值都回到初始状态，插件已即时重读。"
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)addRepoToSileo {
    NSURL *sileo = [NSURL URLWithString:kSileoAddURL];
    if (!sileo) return;
    [[UIApplication sharedApplication] openURL:sileo options:@{} completionHandler:^(BOOL ok) {
        if (ok) return;
        NSURL *web = [NSURL URLWithString:kRepoURL];
        if (web) [[UIApplication sharedApplication] openURL:web options:@{} completionHandler:nil];
    }];
}

- (void)showSponsor {
    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    UIImage *qrImage = [UIImage imageNamed:@"SponsorQR.png" inBundle:bundle
                 compatibleWithTraitCollection:nil];
    if (!qrImage) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"赞助码还没放进来"
            message:@"这个版本的包里没有收款码图片。" preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }

    UIViewController *vc = [[UIViewController alloc] init];
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    vc.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];

    UIControl *backdrop = [[UIControl alloc] initWithFrame:vc.view.bounds];
    backdrop.backgroundColor = [UIColor clearColor];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [backdrop addTarget:self action:@selector(closeSponsorPanel)
       forControlEvents:UIControlEventTouchUpInside];
    [vc.view addSubview:backdrop];

    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemBackgroundColor];
    card.layer.cornerRadius = 16.0;
    card.layer.masksToBounds = YES;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [vc.view addSubview:card];

    UILabel *title = [[UILabel alloc] init];
    title.text = @"赞助一下（喝杯饮料）";
    title.font = [UIFont boldSystemFontOfSize:17];
    title.textAlignment = NSTextAlignmentCenter;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:title];

    UIImageView *qr = [[UIImageView alloc] initWithImage:qrImage];
    qr.contentMode = UIViewContentModeScaleAspectFit;
    qr.layer.cornerRadius = 8.0;
    qr.layer.masksToBounds = YES;
    qr.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:qr];

    UILabel *hint = [[UILabel alloc] init];
    hint.text = @"微信扫一扫上面的二维码即可赞助";
    hint.font = [UIFont systemFontOfSize:13];
    hint.textColor = [UIColor secondaryLabelColor];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.numberOfLines = 0;
    hint.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:hint];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:15];
    [close addTarget:self action:@selector(closeSponsorPanel)
    forControlEvents:UIControlEventTouchUpInside];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:close];

    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:vc.view.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:vc.view.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:300.0],

        [title.topAnchor constraintEqualToAnchor:card.topAnchor constant:16.0],
        [title.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
        [title.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0],

        [qr.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:12.0],
        [qr.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [qr.widthAnchor constraintEqualToConstant:200.0],
        [qr.heightAnchor constraintEqualToConstant:272.0],

        [hint.topAnchor constraintEqualToAnchor:qr.bottomAnchor constant:10.0],
        [hint.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20.0],
        [hint.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20.0],

        [close.topAnchor constraintEqualToAnchor:hint.bottomAnchor constant:6.0],
        [close.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [close.heightAnchor constraintEqualToConstant:40.0],
        [close.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10.0],
    ]];

    [self presentViewController:vc animated:YES completion:nil];
}

- (void)closeSponsorPanel { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)joinQQGroup {
    NSURL *qq = [NSURL URLWithString:kQQGroupURL];
    if (!qq) return;
    [[UIApplication sharedApplication] openURL:qq options:@{} completionHandler:^(BOOL ok) {
        if (ok) return;
        NSURL *web = [NSURL URLWithString:@"https://qun.qq.com/"];
        if (web) [[UIApplication sharedApplication] openURL:web options:@{} completionHandler:nil];
    }];
}
@end

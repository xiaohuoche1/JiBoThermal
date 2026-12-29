#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <IOKit/IOKitLib.h>

static NSString *const kDomain = @"com.jibo.thermal120";
static NSString *const kRepoURL = @"https://xiaohuoche1.github.io/jibo-repo/";
static NSString *const kQQGroupURL = @"mqqapi://card/show_pslcard?src_type=internal"
                                     @"&version=1&uin=934601686&card_type=group&source=qrcode";
static NSString *const kSileoAddURL = @"sileo://source/https://xiaohuoche1.github.io/jibo-repo/";

static void JBNotify(void) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.jibo.thermal120/prefsChanged"), NULL, NULL, YES);
}
static NSMutableDictionary *JBRead(void) {
    CFPreferencesAppSynchronize((CFStringRef)kDomain);
    NSDictionary *d = CFBridgingRelease(CFPreferencesCopyMultiple(NULL, (CFStringRef)kDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    return d ? [d mutableCopy] : [NSMutableDictionary dictionary];
}
static void JBWrite(NSDictionary *p) {
    for (NSString *k in p) CFPreferencesSetAppValue((CFStringRef)k, (__bridge CFPropertyListRef)p[k], (CFStringRef)kDomain);
    CFPreferencesAppSynchronize((CFStringRef)kDomain); JBNotify();
}
static void JBSet(NSString *key, id value) { NSMutableDictionary *p = JBRead(); p[key] = value; JBWrite(p); }

static NSArray *JBAllKeys(void) {
    return @[@"enableThermal", @"enable120", @"lockBrightness", @"disableAutoBrightness", @"spoofThermal",
             @"spoofLevel", @"directBacklight", @"brightness", @"interval", @"safetyValve", @"skipLowPower",
             @"skipScreenOff", @"onlyCharging", @"lock120Global", @"appFPS", @"targetFPS", @"lowPower60",
             @"foregroundOnly", @"thermalDropFPS", @"disableProMotion", @"showFPS", @"logEnabled",
             @"selfProtect", @"startDelay", @"enabled"];
}

// 电池真实温度（伪装温度状态时唯一可信的热度指标）
static NSString *JBBatteryTempText(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (!svc) return @"--";
    CFTypeRef ref = IORegistryEntryCreateCFProperty(svc, CFSTR("Temperature"), kCFAllocatorDefault, 0);
    IOObjectRelease(svc);
    if (!ref) return @"--";
    double raw = [(__bridge NSNumber *)ref doubleValue];
    CFRelease(ref);
    if (raw <= 0) return @"--";
    double c = raw / 100.0;
    if (c > 100.0) c = raw / 10.0;   // 少数机型给的是 1/10 ℃
    if (c < 0.0 || c > 120.0) return @"--";
    return [NSString stringWithFormat:@"%.1f℃", c];
}

// ---------- 应用帧率选择 ----------
@interface JBThermalAppPicker : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, strong) NSArray<NSDictionary *> *apps, *filtered;
@property (nonatomic, strong) NSMutableDictionary *selected;
@end
@implementation JBThermalAppPicker
- (void)viewDidLoad {
    [super viewDidLoad]; self.title = @"应用帧率";
    NSDictionary *stored = JBRead()[@"appFPS"];
    self.selected = [stored isKindOfClass:[NSDictionary class]] ? [stored mutableCopy] : [NSMutableDictionary dictionary];
    NSMutableArray *list = [NSMutableArray array];
    id ws = [NSClassFromString(@"LSApplicationWorkspace") performSelector:@selector(defaultWorkspace)];
    for (id proxy in [ws performSelector:@selector(allInstalledApplications)]) {
        NSString *bid = [proxy performSelector:@selector(bundleIdentifier)];
        NSString *name = [proxy performSelector:@selector(localizedName)] ?: bid;
        NSString *type = nil; @try { type = [proxy performSelector:@selector(applicationType)]; } @catch (id e) {}
        if (!bid || [bid hasPrefix:@"com.apple."]) continue;
        if (type && ![type isEqualToString:@"User"]) continue;
        [list addObject:@{@"id": bid, @"name": name}];
    }
    [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"name"] localizedCompare:b[@"name"]]; }];
    self.apps = list; self.filtered = list;
    UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
    sc.searchResultsUpdater = self; sc.obscuresBackgroundDuringPresentation = NO;
    self.navigationItem.searchController = sc;
}
- (void)updateSearchResultsForSearchController:(UISearchController *)sc {
    NSString *q = sc.searchBar.text.lowercaseString;
    self.filtered = q.length ? [self.apps filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *a, NSDictionary *b) {
        return [[a[@"name"] lowercaseString] containsString:q] || [[a[@"id"] lowercaseString] containsString:q];
    }]] : self.apps;
    [self.tableView reloadData];
}
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.filtered.count; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"c"] ?:
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"c"];
    NSDictionary *app = self.filtered[ip.row];
    cell.textLabel.text = app[@"name"];
    cell.detailTextLabel.text = app[@"id"];
    NSNumber *fps = self.selected[app[@"id"]];
    UILabel *acc = [[UILabel alloc] init];
    acc.font = [UIFont systemFontOfSize:15];
    acc.textColor = [UIColor secondaryLabelColor];
    acc.text = fps ? [NSString stringWithFormat:@"%@Hz", fps] : @"不锁";
    [acc sizeToFit];
    cell.accessoryView = acc;
    return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *app = self.filtered[ip.row];
    NSString *bid = app[@"id"];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:app[@"name"]
                                                                    message:@"这个应用单独锁到多少帧"
                                                             preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"不锁" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self.selected removeObjectForKey:bid]; JBSet(@"appFPS", self.selected); [self.tableView reloadData];
    }]];
    for (NSNumber *v in @[@60, @90, @120]) {
        NSString *title = [NSString stringWithFormat:@"%@Hz", v];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            self.selected[bid] = v; JBSet(@"appFPS", self.selected); [self.tableView reloadData];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    // 横屏/iPad 需要锚点，否则 actionSheet 会直接崩
    sheet.popoverPresentationController.sourceView = tv;
    sheet.popoverPresentationController.sourceRect = [tv rectForRowAtIndexPath:ip];
    [self presentViewController:sheet animated:YES completion:nil];
}
@end

// ---------- 图标行 cell：左边图标 + 黑色左对齐文字 ----------
@interface JBLinkRowCell : UITableViewCell
@property (nonatomic, strong) UIImageView *jbIcon;
@end
@implementation JBLinkRowCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (self) {
        self.textLabel.font = [UIFont systemFontOfSize:17];
        self.textLabel.textColor = [UIColor labelColor];
        _jbIcon = [[UIImageView alloc] init];
        _jbIcon.contentMode = UIViewContentModeScaleAspectFit;
        _jbIcon.tintColor = [UIColor colorWithRed:0.25 green:0.76 blue:0.86 alpha:1.0];
        [self.contentView addSubview:_jbIcon];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = self.contentView.bounds.size.height;
    CGFloat w = self.contentView.bounds.size.width;
    _jbIcon.frame = CGRectMake(16, (h - 26) / 2.0, 26, 26);
    self.textLabel.frame = CGRectMake(58, 0, w - 74, h);
}
@end

// ---------- 美化设置页 ----------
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
    NSMutableDictionary *_jbVals;
    CADisplayLink *_jbProbeLink;
    NSUInteger _jbProbeFrames;
    NSTimeInterval _jbProbeStart;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"季伯温控/120hz";

    _jbHeader = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 186)];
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
    _jbTitle.font = [UIFont boldSystemFontOfSize:26];
    _jbTitle.textColor = UIColor.whiteColor;
    [_jbHeader addSubview:_jbTitle];

    _jbSub = [[UILabel alloc] init];
    _jbSub.numberOfLines = 4;
    _jbSub.font = [UIFont systemFontOfSize:13.5];
    _jbSub.textColor = [UIColor.whiteColor colorWithAlphaComponent:0.94];
    [_jbHeader addSubview:_jbSub];

    [self jbReloadHeaderInfo];
    [self jbLayoutHeader:[UIScreen mainScreen].bounds.size.width];
    self.table.tableHeaderView = _jbHeader;
}

// 实时刷新头图：亮度每 0.4 秒读一次，帧率每秒统计一次
- (void)jbReloadHeaderInfo {
    NSArray *states = @[@"正常", @"轻微发热", @"发热", @"严重发热"];
    NSProcessInfoThermalState ts = [NSProcessInfo processInfo].thermalState;
    NSUInteger idx = (NSUInteger)MIN((NSInteger)ts, 3);
    CGFloat b = [UIScreen mainScreen].brightness;
    NSMutableString *text = [NSMutableString stringWithFormat:@"当前亮度：%.0f%% · 电池 %@\n温度状态：%@ · 最高刷新率：%ldHz",
        b * 100, JBBatteryTempText(), states[idx], (long)[UIScreen mainScreen].maximumFramesPerSecond];
    if (_jbShowFPS) {
        [text appendFormat:@"\n实测刷新：%.0fHz", _jbMeasuredFPS];
    }
    _jbSub.text = text;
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
    if (_jbLabelStamp == 0 || now - _jbLabelStamp >= 0.4) {
        _jbLabelStamp = now;
        [self jbReloadHeaderInfo];
    }
}

- (void)jbStartTicker {
    if (_jbLink) return;
    _jbLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(jbTick:)];
    [_jbLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}
- (void)jbStopTicker {
    [_jbLink invalidate];
    _jbLink = nil;
}

// tableHeaderView 不受 Auto Layout 管辖，宽度必须在表格真正布局后再校正一次，
// 否则初次 viewDidLoad 时宽度过窄，头图会被挤成左侧一条竖条
- (void)jbLayoutHeader:(CGFloat)w {
    if (w <= 0) return;
    _jbHeader.frame = CGRectMake(0, 0, w, 186);
    _jbGrad.frame = CGRectMake(16, 12, w - 32, 162);
    _jbTitle.frame = CGRectMake(36, 32, w - 72, 40);
    _jbSub.frame = CGRectMake(36, 82, w - 72, 80);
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
    _jbVals = JBRead();
    _jbShowFPS = [_jbVals[@"showFPS"] boolValue];
    [self jbReloadHeaderInfo];
    [self jbStartTicker];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self jbStopTicker];
}

- (PSSpecifier *)switchSpec:(NSString *)name key:(NSString *)key def:(BOOL)def {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self
        set:@selector(setSwitch:specifier:) get:@selector(getSwitch:) detail:nil cell:PSSwitchCell edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:@(def) forKey:@"default"];
    // 显式指定偏好域，避免拨动开关写进设置包自己的域
    [s setProperty:kDomain forKey:@"defaults"];
    return s;
}
- (id)getSwitch:(PSSpecifier *)s {
    NSString *key = [s propertyForKey:@"key"];
    id v = _jbVals[key];
    if (v == nil && [key isEqualToString:@"enableThermal"]) {
        // 老版本用的是 enabled，升级后沿用旧值
        id legacy = _jbVals[@"enabled"];
        if (legacy) return legacy;
    }
    return v ?: [s propertyForKey:@"default"];
}
- (void)setSwitch:(id)v specifier:(PSSpecifier *)s {
    NSString *key = [s propertyForKey:@"key"];
    _jbVals[key] = v;
    JBSet(key, v);
    if ([key isEqualToString:@"showFPS"]) {
        _jbShowFPS = [v boolValue];
        [self jbReloadHeaderInfo];
    }
}

- (PSSpecifier *)iconRowSpec:(NSString *)name icon:(NSString *)symbol action:(SEL)action {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self
        set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
    s->action = action;
    [s setProperty:symbol forKey:@"jbIcon"];
    return s;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = nil;
    if (indexPath.row >= 0 && indexPath.row < (NSInteger)_specifiers.count)
        spec = _specifiers[indexPath.row];
    NSString *symbol = [spec propertyForKey:@"jbIcon"];
    if (!symbol) return [super tableView:tableView cellForRowAtIndexPath:indexPath];

    JBLinkRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"JBLinkRow"];
    if (!cell) cell = [[JBLinkRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"JBLinkRow"];
    cell.textLabel.text = [spec name];
    cell.textLabel.textColor = [UIColor labelColor];
    cell.textLabel.textAlignment = NSTextAlignmentLeft;
    UIImage *img = [UIImage systemImageNamed:symbol];
    cell.jbIcon.image = [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    cell.jbIcon.hidden = (img == nil);
    return cell;
}

- (PSSpecifier *)segmentSpec:(NSString *)name key:(NSString *)key values:(NSArray *)values titles:(NSArray *)titles def:(id)def {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self
        set:@selector(setSegment:specifier:) get:@selector(getSegment:) detail:nil cell:PSSegmentCell edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:def forKey:@"default"];
    [s setProperty:values forKey:PSValidValuesKey];
    [s setProperty:titles forKey:PSValidTitlesKey];
    return s;
}
- (id)getSegment:(PSSpecifier *)s {
    NSString *key = [s propertyForKey:@"key"];
    return _jbVals[key] ?: [s propertyForKey:@"default"];
}
- (void)setSegment:(id)v specifier:(PSSpecifier *)s {
    NSString *key = [s propertyForKey:@"key"];
    _jbVals[key] = v;
    JBSet(key, v);
}

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    NSMutableArray *specs = [NSMutableArray array];
    _jbVals = JBRead();

    [specs addObject:[PSSpecifier groupSpecifierWithName:@"总开关"]];
    [specs addObject:[self switchSpec:@"温控开关（锁亮度）" key:@"enableThermal" def:YES]];
    [specs addObject:[self switchSpec:@"120Hz 开关" key:@"enable120" def:YES]];
    if (_jbVals[@"lastSelfProtect"] || (_jbVals[@"bootCount"] && [_jbVals[@"bootCount"] integerValue] >= 3)) {
        PSSpecifier *warn = [PSSpecifier groupSpecifierWithName:@"⚠️ 自保护动过手"];
        [warn setProperty:@"20 秒内连续启动 3 次时插件会临时降级（本次会话只留温控）；连续 4 次才会持久关掉两个开关。稳定跑满 60 秒后启动计数会自动清零。" forKey:PSFooterTextGroupKey];
        [specs addObject:warn];
        [specs addObject:[self iconRowSpec:@"清除这条提示" icon:@"xmark.circle" action:@selector(clearSelfProtect)]];
    }

    [specs addObject:[PSSpecifier groupSpecifierWithName:@"🌡 温控锁亮度"]];
    [specs addObject:[self switchSpec:@"锁定亮度（户外不自动变暗）" key:@"lockBrightness" def:YES]];
    [specs addObject:[self switchSpec:@"关闭自动亮度" key:@"disableAutoBrightness" def:YES]];
    [specs addObject:[self switchSpec:@"温度状态伪装（骗系统没发热）" key:@"spoofThermal" def:YES]];
    [specs addObject:[self segmentSpec:@"伪装档位" key:@"spoofLevel" values:@[@0, @1]
                                titles:@[@"正常", @"轻微发热"] def:@0]];
    [specs addObject:[self switchSpec:@"直写背光（绕过发热亮度上限）" key:@"directBacklight" def:YES]];
    PSSpecifier *slider = [PSSpecifier preferenceSpecifierNamed:@"锁定亮度值" target:self
        set:@selector(setBrightness:specifier:) get:@selector(getBrightness:) detail:nil cell:PSSliderCell edit:nil];
    [slider setProperty:@0.3 forKey:@"min"]; [slider setProperty:@1.0 forKey:@"max"];
    [slider setProperty:@YES forKey:@"showValue"];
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

    // ---------- 底部：图标行样式（支持作者 / QQ 群 / 作者源） ----------
    [specs addObject:[PSSpecifier groupSpecifierWithName:@"关于"]];
    [specs addObject:[self iconRowSpec:@"支持作者（赞助 / 反馈）" icon:@"heart.fill" action:@selector(showSponsor)]];
    [specs addObject:[self iconRowSpec:@"加入 QQ 群 934601686" icon:@"person.2.fill" action:@selector(joinQQGroup)]];
    [specs addObject:[self iconRowSpec:@"添加作者源（Sileo）" icon:@"shippingbox.fill" action:@selector(addRepoToSileo)]];

    PSSpecifier *footer = [PSSpecifier groupSpecifierWithName:nil];
    [footer setProperty:[NSString stringWithFormat:@"季伯软件源：%@\n"
                 @"锁亮度是把系统发热压暗的亮度拉回锁定值，手机该发热还是发热，户外长时间最高亮度注意烫手和耗电。"
                 @"120Hz 锁定对不支持高刷的应用无效。改完设置立即生效，个别应用需重开。",
                 kRepoURL]
                 forKey:PSFooterTextGroupKey];
    [specs addObject:footer];
    _specifiers = specs;
    return _specifiers;
}
- (void)openPicker { [self.navigationController pushViewController:[[JBThermalAppPicker alloc] init] animated:YES]; }
- (id)getBrightness:(PSSpecifier *)s { return _jbVals[@"brightness"] ?: @1.0; }
- (void)setBrightness:(id)v specifier:(PSSpecifier *)s { _jbVals[@"brightness"] = v; JBSet(@"brightness", v); }

// 一次性实测：挂 CADisplayLink 跑 1 秒，数帧数，弹窗报结果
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
    _jbProbeLink = nil;
    [self showProbeResult:fps];
}

- (void)showProbeResult:(double)fps {
    NSDictionary *p = JBRead();
    NSInteger maxFPS = (NSInteger)[UIScreen mainScreen].maximumFramesPerSecond;
    BOOL e120 = p[@"enable120"] ? [p[@"enable120"] boolValue] : YES;
    NSInteger t = [p[@"targetFPS"] integerValue] > 0 ? [p[@"targetFPS"] integerValue] : 120;
    NSString *targetTxt = e120 ? [NSString stringWithFormat:@"锁定目标 %ldHz", (long)t] : @"120Hz 开关已关（未锁）";
    NSArray *states = @[@"正常", @"轻微发热", @"发热", @"严重发热"];
    NSUInteger ti = (NSUInteger)MIN((NSInteger)[NSProcessInfo processInfo].thermalState, 3);
    NSString *verdict;
    if (!e120) {
        verdict = fps >= 100 ? @"没锁也是 120Hz：这台机器本身在跑高刷。"
                 : (fps >= 50 ? @"当前约 60Hz（未锁定时系统按需给帧）。" : @"实测偏低，可能页面静止或系统在限帧。");
    } else if (fps >= 100) {
        verdict = @"已跑满 120Hz，锁定生效。";
    } else if (fps >= 85) {
        verdict = [NSString stringWithFormat:@"锁定 %ldHz，接近但没跑满：可能是 ProMotion 自适应或应用内帧率上限。", (long)t];
    } else if (fps >= 50) {
        verdict = @"实测约 60Hz：看下低电量模式 / 发热降帧 / 只在前台锁这些开关，或这台机器屏幕最高只有 60Hz。";
    } else {
        verdict = @"实测低于 60Hz：页面没动或有帧率限制，换个会滚动的应用再测一次更准。";
    }
    NSString *msg = [NSString stringWithFormat:
        @"实测刷新率：%.0f Hz\n屏幕最高：%ld Hz\n%@\n温度状态：%@%@\n\n%@\n\n（这是 1 秒实测值，再点一次可重测）",
        fps, (long)maxFPS, targetTxt, states[ti],
        [NSProcessInfo processInfo].isLowPowerModeEnabled ? @" · 低电量模式开着" : @"",
        verdict];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"刷新率检测"
        message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"再测一次" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self probeFPS];
        });
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)clearSelfProtect {
    CFPreferencesSetAppValue(CFSTR("lastSelfProtect"), NULL, (CFStringRef)kDomain);
    CFPreferencesSetAppValue(CFSTR("bootCount"), (__bridge CFPropertyListRef)@0, (CFStringRef)kDomain);
    CFPreferencesAppSynchronize((CFStringRef)kDomain);
    JBNotify();
    _specifiers = nil;
    _jbVals = JBRead();
    [self reloadSpecifiers];
}

- (void)resetDefaults {
    CFPreferencesAppSynchronize((CFStringRef)kDomain);
    for (NSString *key in JBAllKeys())
        CFPreferencesSetAppValue((CFStringRef)key, NULL, (CFStringRef)kDomain);
    CFPreferencesAppSynchronize((CFStringRef)kDomain);
    JBNotify();
    _specifiers = nil;
    _jbVals = JBRead();
    [self reloadSpecifiers];
    [self jbReloadHeaderInfo];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"已恢复默认"
        message:@"所有开关和数值都回到初始状态，插件已即时重读。" preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

// 添加作者源：优先直接调 Sileo 的 add-source 深链，失败退回源主页
- (void)addRepoToSileo {
    NSURL *sileo = [NSURL URLWithString:kSileoAddURL];
    if (sileo) {
        [[UIApplication sharedApplication] openURL:sileo options:@{} completionHandler:^(BOOL ok) {
            if (ok) return;
            NSURL *web = [NSURL URLWithString:kRepoURL];
            if (web) [[UIApplication sharedApplication] openURL:web options:@{} completionHandler:nil];
        }];
    }
}

/// 弹出赞助面板：半透明蒙层 + 圆角卡片 + 收款码
- (void)showSponsor {
    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    UIImage *qrImage = [UIImage imageNamed:@"SponsorQR.png" inBundle:bundle compatibleWithTraitCollection:nil];
    if (!qrImage) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"赞助码还没放进来"
            message:@"这个版本的包里没有收款码图片，等我放进去后这里就能显示。" preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }

    UIViewController *vc = [[UIViewController alloc] init];
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    vc.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];

    UIControl *backdrop = [[UIControl alloc] initWithFrame:vc.view.bounds];
    backdrop.backgroundColor = [UIColor clearColor];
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
    hint.text = @"微信扫一扫上面的二维码即可赞助，也可以截图后从相册选图付款";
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

- (void)closeSponsorPanel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

/// 加入 QQ 群：优先群名片深链，失败退回网页
- (void)joinQQGroup {
    NSURL *qq = [NSURL URLWithString:kQQGroupURL];
    if (qq) {
        [[UIApplication sharedApplication] openURL:qq options:@{} completionHandler:^(BOOL ok) {
            if (!ok) {
                NSURL *web = [NSURL URLWithString:@"https://qun.qq.com/"];
                if (web) [[UIApplication sharedApplication] openURL:web
                                                            options:@{}
                                                  completionHandler:nil];
            }
        }];
    }
}
@end

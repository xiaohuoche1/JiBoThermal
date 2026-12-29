#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>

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

// ---------- 应用选择 ----------
@interface JBThermalAppPicker : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, strong) NSArray<NSDictionary *> *apps, *filtered;
@property (nonatomic, strong) NSMutableSet<NSString *> *selected;
@end
@implementation JBThermalAppPicker
- (void)viewDidLoad {
    [super viewDidLoad]; self.title = @"120Hz 应用选择";
    self.selected = [NSMutableSet setWithArray:JBRead()[@"lock120Apps"] ?: @[]];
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
    cell.textLabel.text = app[@"name"]; cell.detailTextLabel.text = app[@"id"];
    cell.accessoryType = [self.selected containsObject:app[@"id"]] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSString *bid = self.filtered[ip.row][@"id"];
    if ([self.selected containsObject:bid]) [self.selected removeObject:bid]; else [self.selected addObject:bid];
    JBSet(@"lock120Apps", self.selected.allObjects);
    [tv reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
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
        _jbIcon.opaque = NO;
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
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"季伯温控/120hz";

    _jbHeader = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 170)];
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
    _jbSub.numberOfLines = 2;
    _jbSub.font = [UIFont systemFontOfSize:15];
    _jbSub.textColor = [UIColor.whiteColor colorWithAlphaComponent:0.92];
    [_jbHeader addSubview:_jbSub];

    [self jbReloadHeaderInfo];
    [self jbLayoutHeader:[UIScreen mainScreen].bounds.size.width];
    self.table.tableHeaderView = _jbHeader;
}

- (void)jbReloadHeaderInfo {
    NSArray *states = @[@"正常", @"轻微发热", @"发热", @"严重发热"];
    NSProcessInfoThermalState ts = [NSProcessInfo processInfo].thermalState;
    NSUInteger idx = (NSUInteger)MIN((NSInteger)ts, 3);
    _jbSub.text = [NSString stringWithFormat:@"当前温度状态：%@\n当前亮度：%.0f%% · 最高刷新率：%ldHz",
        states[idx], [UIScreen mainScreen].brightness * 100,
        (long)[UIScreen mainScreen].maximumFramesPerSecond];
}

// tableHeaderView 不受 Auto Layout 管辖，宽度必须在表格真正布局后再校正一次，
// 否则初次 viewDidLoad 时宽度过窄，头图会被挤成左侧一条竖条
- (void)jbLayoutHeader:(CGFloat)w {
    if (w <= 0) return;
    _jbHeader.frame = CGRectMake(0, 0, w, 170);
    _jbGrad.frame = CGRectMake(16, 12, w - 32, 146);
    _jbTitle.frame = CGRectMake(36, 34, w - 72, 40);
    _jbSub.frame = CGRectMake(36, 82, w - 72, 60);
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
    [self jbReloadHeaderInfo];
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
- (id)getSwitch:(PSSpecifier *)s { return JBRead()[[s propertyForKey:@"key"]] ?: [s propertyForKey:@"default"]; }
- (void)setSwitch:(id)v specifier:(PSSpecifier *)s {
    JBSet([s propertyForKey:@"key"], v);
    // 清掉 specifier 缓存，让「全局锁定」开关能即时带出/收掉应用选择行
    _specifiers = nil;
    [self reloadSpecifiers];
}

// 图标行：沿用 PSButtonCell 的点击分发，只是换 cell 样式（图标 + 黑字左对齐）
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

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    NSMutableArray *specs = [NSMutableArray array];
    NSDictionary *p = JBRead();
    [specs addObject:[PSSpecifier groupSpecifierWithName:@"总开关"]];
    [specs addObject:[self switchSpec:@"启用季伯温控/120hz" key:@"enabled" def:YES]];
    [specs addObject:[PSSpecifier groupSpecifierWithName:@"🌡 温控锁亮度"]];
    [specs addObject:[self switchSpec:@"锁定亮度（户外不自动变暗）" key:@"lockBrightness" def:YES]];
    [specs addObject:[self switchSpec:@"关闭自动亮度" key:@"disableAutoBrightness" def:YES]];
    [specs addObject:[self switchSpec:@"温度状态伪装（骗系统没发热）" key:@"spoofThermal" def:YES]];
    [specs addObject:[self switchSpec:@"直写背光（绕过发热亮度上限）" key:@"directBacklight" def:YES]];
    PSSpecifier *slider = [PSSpecifier preferenceSpecifierNamed:@"锁定亮度值" target:self
        set:@selector(setBrightness:specifier:) get:@selector(getBrightness:) detail:nil cell:PSSliderCell edit:nil];
    [slider setProperty:@0.3 forKey:@"min"]; [slider setProperty:@1.0 forKey:@"max"];
    [slider setProperty:@YES forKey:@"showValue"];
    [specs addObject:slider];
    [specs addObject:[PSSpecifier groupSpecifierWithName:@"⚡ 120Hz 锁定"]];
    [specs addObject:[self switchSpec:@"启用 120Hz 锁定" key:@"lock120" def:YES]];
    BOOL global = p[@"lock120Global"] ? [p[@"lock120Global"] boolValue] : YES;
    [specs addObject:[self switchSpec:@"全局锁定（关 = 只对选定应用）" key:@"lock120Global" def:YES]];
    if (!global) {
        [specs addObject:[self iconRowSpec:@"选择要锁 120Hz 的应用" icon:@"square.grid.3x3.fill" action:@selector(openPicker)]];
    }
    PSSpecifier *fps = [PSSpecifier preferenceSpecifierNamed:@"目标帧率" target:self
        set:@selector(setFPS:specifier:) get:@selector(getFPS:) detail:nil cell:PSSegmentCell edit:nil];
    [fps setProperty:@[@60, @90, @120] forKey:PSValidValuesKey];
    [fps setProperty:@[@"60Hz", @"90Hz", @"120Hz"] forKey:PSValidTitlesKey];
    [specs addObject:fps];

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
- (id)getBrightness:(PSSpecifier *)s { return JBRead()[@"brightness"] ?: @1.0; }
- (void)setBrightness:(id)v specifier:(PSSpecifier *)s { JBSet(@"brightness", v); }
- (id)getFPS:(PSSpecifier *)s { return JBRead()[@"targetFPS"] ?: @120; }
- (void)setFPS:(id)v specifier:(PSSpecifier *)s { JBSet(@"targetFPS", v); }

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

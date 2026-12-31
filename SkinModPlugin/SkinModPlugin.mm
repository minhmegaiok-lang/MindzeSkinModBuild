#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "MindzeBridge.h"
#import "SkinEngine.h"
#import "GuestResetManager.h"

static IMP gOrigLabelSetText = NULL;
static IMP gOrigSegInitWithItems = NULL;

static NSDictionary<NSString *, NSString *> *viTranslationMap(void) {
    static NSDictionary<NSString *, NSString *> *map = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        map = @{
            @"Streamer Mode":   @"Chế độ ẩn quay (Streamer)",
            @"Enable ESP":      @"Bật ESP",
            @"Line":            @"Đường kẻ (Line)",
            @"Box":             @"Khung địch (Box)",
            @"Health":          @"Thanh máu (HP)",
            @"Name":            @"Tên người chơi",
            @"Distance":        @"Khoảng cách",
            @"Player Count":    @"Đếm số địch",
            @"Skeleton":        @"Khung xương",
            @"ESP Distance":    @"Tầm hiển thị ESP",
            @"FOV Circle":      @"Vòng tròn FOV",
            @"FOV Size":        @"Kích thước FOV",
            @"Aim Silent":      @"Aim Ngầm (Silent)",
            @"Kill Game AA":    @"Tắt Aim Assist gốc",
            @"Aim Behind Wall": @"Aim xuyên tường",
            @"Ignore Knocked":  @"Bỏ qua địch gục",
            @"Line to Target":  @"Đường tới mục tiêu",
            @"Aim Position":    @"Vị trí khóa Aim",
            @"Head":            @"Đầu",
            @"Neck":            @"Cổ",
            @"Chest":           @"Ngực",
            @"Target":          @"Ưu tiên mục tiêu",
            @"Crosshair":       @"Gần tâm",
            @"Low HP":          @"Máu thấp",
            @"Closest":         @"Gần nhất",
            @"Aim Distance":    @"Tầm khóa Aim",
            @"Headshot Rate":   @"Tỉ lệ Headshot",
            @"Auto Fire":       @"Tự động bắn",
            @"Smoothness":      @"Độ mượt Aim",
            @"Visibility Check":@"Kiểm tra tầm nhìn",
            @"Reset Settings":  @"Đặt lại cài đặt",
        };
    });
    return map;
}

static void swizzled_UILabel_setText(id self, SEL _cmd, NSString *text) {
    if (text && [text isKindOfClass:[NSString class]]) {
        NSString *vi = viTranslationMap()[text];
        if (vi) text = vi;
    }
    if (gOrigLabelSetText) ((void (*)(id, SEL, NSString *))gOrigLabelSetText)(self, _cmd, text);
}

static id swizzled_UISeg_initWithItems(id self, SEL _cmd, NSArray *items) {
    if (items && [items isKindOfClass:[NSArray class]]) {
        NSDictionary<NSString *, NSString *> *map = viTranslationMap();
        NSMutableArray *mapped = [NSMutableArray arrayWithCapacity:items.count];
        BOOL changed = NO;
        for (id it in items) {
            if ([it isKindOfClass:[NSString class]] && map[(NSString *)it]) {
                [mapped addObject:map[(NSString *)it]];
                changed = YES;
            } else {
                [mapped addObject:it];
            }
        }
        if (changed) items = mapped;
    }
    return gOrigSegInitWithItems
        ? ((id (*)(id, SEL, NSArray *))gOrigSegInitWithItems)(self, _cmd, items)
        : nil;
}

static UIWindow *FindKeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) return w;
        }
    }
    return UIApplication.sharedApplication.windows.firstObject;
}

@interface SkinModViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@end

@implementation SkinModViewController {
    UILabel *_statusLabel;
    UISegmentedControl *_catSegment;
    UITableView *_tableView;
    NSArray<SkinItemModel *> *_filtered;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.07 green:0.08 blue:0.10 alpha:0.98];
    self.title = @"Mod Skin Kernel (FFVN 1.135.1)";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"Đóng" style:UIBarButtonItemStyleDone target:self action:@selector(closeSelf)];

    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;

    _statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(14, 62, w - 28, 38)];
    _statusLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _statusLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    _statusLabel.textColor = [UIColor colorWithRed:0.45 green:0.95 blue:0.65 alpha:1.0];
    _statusLabel.numberOfLines = 2;
    [self.view addSubview:_statusLabel];

    _catSegment = [[UISegmentedControl alloc] initWithItems:@[@"Tất cả", @"Áo/Quần", @"Ba lô", @"RAM"]];
    _catSegment.frame = CGRectMake(14, 106, w - 28, 30);
    _catSegment.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _catSegment.selectedSegmentIndex = 0;
    [_catSegment addTarget:self action:@selector(refreshStatusAndList) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:_catSegment];

    CGFloat footerH = 104;
    _tableView = [[UITableView alloc] initWithFrame:CGRectMake(0, 142, w, h - 142 - footerH)
                                              style:UITableViewStyleInsetGrouped];
    _tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _tableView.backgroundColor = UIColor.clearColor;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    [self.view addSubview:_tableView];

    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, h - footerH, w, footerH)];
    footer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
    CGFloat bw = (w - 36) / 2.0;
    [footer addSubview:[self makeBtn:@"Quét Avatar RAM" color:[UIColor colorWithRed:0.16 green:0.44 blue:0.74 alpha:1]
                               frame:CGRectMake(12, 8, bw, 40) action:@selector(onScanRam)]];
    [footer addSubview:[self makeBtn:@"Áp dụng Skin" color:[UIColor colorWithRed:0.15 green:0.62 blue:0.32 alpha:1]
                               frame:CGRectMake(24 + bw, 8, bw, 40) action:@selector(onApply)]];
    [footer addSubview:[self makeBtn:@"Khôi phục Gốc" color:[UIColor colorWithRed:0.68 green:0.42 blue:0.12 alpha:1]
                               frame:CGRectMake(12, 54, bw, 40) action:@selector(onRestore)]];
    [footer addSubview:[self makeBtn:@"Reset Acc Khách" color:[UIColor colorWithRed:0.74 green:0.18 blue:0.22 alpha:1]
                               frame:CGRectMake(24 + bw, 54, bw, 40) action:@selector(onResetGuest)]];
    [self.view addSubview:footer];
    [self refreshStatusAndList];
}

- (UIButton *)makeBtn:(NSString *)title color:(UIColor *)bg frame:(CGRect)f action:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = f; b.backgroundColor = bg; b.layer.cornerRadius = 8;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)refreshStatusAndList {
    BOOL ready = MindzeBridge::isReady();
    uint64_t lp = MindzeBridge::liveLocalPlayer();
    _statusLabel.text = [NSString stringWithFormat:@"KRW: %@ | LocalPlayer: 0x%llx\nAvatarManager (+0x710) | RAM Slots: %lu",
                         ready ? @"SẴN SÀNG" : @"CHƯA BẬT", lp, (unsigned long)[SkinEngine shared].scannedSlotCount];
    NSArray<NSString *> *cats = @[@"all", @"outfit", @"bag", @"ram"];
    NSString *sel = cats[_catSegment.selectedSegmentIndex];
    NSMutableArray *list = [NSMutableArray array];
    for (SkinItemModel *m in [SkinEngine shared].items) {
        if ([sel isEqualToString:@"all"]) [list addObject:m];
        else if ([sel isEqualToString:@"ram"]) { if (m.liveRamAddr != 0) [list addObject:m]; }
        else if ([m.category isEqualToString:sel]) [list addObject:m];
    }
    _filtered = list;
    [_tableView reloadData];
}

- (void)showAlert:(NSString *)title msg:(NSString *)msg {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)onScanRam {
    NSString *msg = [[SkinEngine shared] scanAllLiveSkinsInRAM];
    [self refreshStatusAndList];
    [self showAlert:@"Quét Avatar RAM" msg:msg];
}
- (void)onApply {
    NSString *msg = [[SkinEngine shared] applyEnabledSkins];
    [self refreshStatusAndList];
    [self showAlert:@"Áp dụng Skin" msg:msg];
}
- (void)onRestore {
    NSString *msg = [[SkinEngine shared] restoreOriginalSkins];
    [self showAlert:@"Khôi phục Gốc" msg:msg];
}
- (void)onResetGuest {
    GuestResetResult *r = [GuestResetManager resetFreeFireGuestAccount];
    [self showAlert:@"Reset Acc Khách" msg:r.summary];
}
- (void)closeSelf { [self dismissViewControllerAnimated:YES completion:nil]; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _filtered.count; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"SkinCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"SkinCell"];
        cell.backgroundColor = [UIColor colorWithRed:0.13 green:0.14 blue:0.18 alpha:1.0];
        cell.textLabel.textColor = UIColor.whiteColor;
        cell.textLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        cell.detailTextLabel.textColor = [UIColor colorWithWhite:0.68 alpha:1.0];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    SkinItemModel *m = _filtered[ip.row];
    cell.textLabel.text = m.name;
    cell.detailTextLabel.text = m.liveRamAddr
        ? [NSString stringWithFormat:@"RAM 0x%llx | ID %u", m.liveRamAddr, m.sourceItemId]
        : [NSString stringWithFormat:@"%u -> %u (%@)", m.sourceItemId, m.targetSkinId, m.category];
    UISwitch *sw = [[UISwitch alloc] init];
    sw.on = m.enabled; sw.tag = ip.row;
    [sw addTarget:self action:@selector(toggleChanged:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = sw;
    return cell;
}
- (void)toggleChanged:(UISwitch *)sw {
    if (sw.tag < 0 || sw.tag >= (NSInteger)_filtered.count) return;
    _filtered[sw.tag].enabled = sw.isOn;
    [[SkinEngine shared] saveConfig];
}
@end

@interface SkinModOverlay : NSObject
@end

@implementation SkinModOverlay {
    UIButton *_floatingBtn;
}
+ (instancetype)shared {
    static SkinModOverlay *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [[SkinModOverlay alloc] init]; });
    return inst;
}
- (void)installButton {
    UIWindow *w = FindKeyWindow();
    if (!w || _floatingBtn.superview == w) return;
    [_floatingBtn removeFromSuperview];
    _floatingBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _floatingBtn.frame = CGRectMake(w.bounds.size.width - 78, 120, 68, 34);
    _floatingBtn.backgroundColor = [UIColor colorWithRed:0.90 green:0.18 blue:0.45 alpha:0.94];
    _floatingBtn.layer.cornerRadius = 17;
    [_floatingBtn setTitle:@"SKIN" forState:UIControlStateNormal];
    [_floatingBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    _floatingBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    [_floatingBtn addTarget:self action:@selector(openPanel) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
    [_floatingBtn addGestureRecognizer:pan];
    [w addSubview:_floatingBtn];
}
- (void)onPan:(UIPanGestureRecognizer *)g {
    UIView *sv = _floatingBtn.superview;
    if (!sv) return;
    CGPoint t = [g translationInView:sv];
    _floatingBtn.center = CGPointMake(_floatingBtn.center.x + t.x, _floatingBtn.center.y + t.y);
    [g setTranslation:CGPointZero inView:sv];
}
- (void)openPanel {
    UIWindow *w = FindKeyWindow();
    UIViewController *root = w.rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    if (!root) return;
    SkinModViewController *vc = [[SkinModViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [root presentViewController:nav animated:YES completion:nil];
}
@end

__attribute__((constructor))
static void SkinModPluginEntry(void) {
    Method mLbl = class_getInstanceMethod([UILabel class], @selector(setText:));
    if (mLbl) gOrigLabelSetText = method_setImplementation(mLbl, (IMP)swizzled_UILabel_setText);
    Method mSeg = class_getInstanceMethod([UISegmentedControl class], @selector(initWithItems:));
    if (mSeg) gOrigSegInitWithItems = method_setImplementation(mSeg, (IMP)swizzled_UISeg_initWithItems);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[SkinModOverlay shared] installButton];
    });
}

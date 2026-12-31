#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "MindzeBridge.h"
#import "AimTargetEngine.h"
#import "GuestResetManager.h"

static IMP gOrigESPConfigLayers = NULL;
static IMP gOrigESPUpdateFrame = NULL;
static IMP gOrigModMenuLoadTab = NULL;
static IMP gOrigModMenuTouch = NULL;
static IMP gOrigESPAimAppear = NULL;
static IMP gOrigLabelSetText = NULL;
static IMP gOrigSegInitWithItems = NULL;

static CAShapeLayer *gAimTargetFovLayer = nil;
static UIView *gInjectedAimSection = nil;
static UILabel *gNativeAimStatusLbl = nil;
static UILabel *gNativeFovLbl = nil;
static UILabel *gNativeSmoothLbl = nil;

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

static void applyShadowToLayer(CALayer *layer, CGFloat radius) {
    if (!layer) return;
    layer.shadowColor = UIColor.blackColor.CGColor;
    layer.shadowOffset = CGSizeZero;
    layer.shadowOpacity = 0.92f;
    layer.shadowRadius = radius;
}

// Root-level ESP Pro styling + Aim Target FOV ring inside HUDMainApplicationDelegate._window (ESP_View)
static void applyRootESPAndFovOnESPView(UIView *espView) {
    if (![espView isKindOfClass:[UIView class]]) return;
    AimTargetEngine *at = [AimTargetEngine shared];

    // 1. Draw Aim Target FOV Circle directly inside ESP_View's secureCanvas / window (stays visible over Free Fire!)
    UIView *secureCanvas = nil;
    @try { secureCanvas = [espView valueForKey:@"secureCanvas"]; } @catch (NSException *e) { secureCanvas = nil; }
    CALayer *hostLayer = (secureCanvas && secureCanvas.bounds.size.width > 10)
        ? secureCanvas.layer
        : (espView.window ? espView.window.layer : espView.layer);

    if (!gAimTargetFovLayer) {
        gAimTargetFovLayer = [CAShapeLayer layer];
        gAimTargetFovLayer.fillColor = UIColor.clearColor.CGColor;
        gAimTargetFovLayer.lineWidth = 2.0f;
        gAimTargetFovLayer.zPosition = 9995.0f;
        applyShadowToLayer(gAimTargetFovLayer, 2.0f);
    }
    if (gAimTargetFovLayer.superlayer != hostLayer) {
        [gAimTargetFovLayer removeFromSuperlayer];
        [hostLayer addSublayer:gAimTargetFovLayer];
    }

    if (at.enabled && at.showFovCircle && hostLayer.bounds.size.width > 10) {
        CGRect b = hostLayer.bounds;
        CGFloat minDim = MIN(b.size.width, b.size.height);
        CGFloat r = (at.fovDegrees / 60.0f) * (minDim * 0.45f);
        if (r < 20.0f) r = 20.0f;
        if (r > minDim * 0.48f) r = minDim * 0.48f;
        CGPoint c = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
        gAimTargetFovLayer.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(c.x - r, c.y - r, r * 2.0f, r * 2.0f)].CGPath;
        UIColor *ringCol = at.isLocked
            ? [UIColor colorWithRed:0.0f green:1.0f blue:0.48f alpha:0.95f]
            : [UIColor colorWithRed:0.0f green:0.95f blue:1.0f alpha:0.88f];
        gAimTargetFovLayer.strokeColor = ringCol.CGColor;
        gAimTargetFovLayer.hidden = NO;
    } else {
        gAimTargetFovLayer.hidden = YES;
    }

    // 2. Fix Mindze's own ESP layers at the root
    if (!at.espProStyle) return;
    @try {
        CAShapeLayer *box        = [espView valueForKey:@"boxLayer"];
        CAShapeLayer *boxBot     = [espView valueForKey:@"boxBotLayer"];
        CAShapeLayer *boxKnock   = [espView valueForKey:@"boxKnockedLayer"];
        CAShapeLayer *bone       = [espView valueForKey:@"boneLayer"];
        CAShapeLayer *boneBot    = [espView valueForKey:@"boneBotLayer"];
        CAShapeLayer *boneKnock  = [espView valueForKey:@"boneKnockedLayer"];
        CAShapeLayer *snap       = [espView valueForKey:@"snaplineLayer"];
        CAShapeLayer *snapBot    = [espView valueForKey:@"snaplineBotLayer"];
        CAShapeLayer *snapKnock  = [espView valueForKey:@"snaplineKnockedLayer"];
        NSArray *textPool        = [espView valueForKey:@"textLayerPool"];

        if ([box isKindOfClass:[CAShapeLayer class]]) {
            box.strokeColor = [UIColor colorWithRed:1.0f green:0.16f blue:0.37f alpha:1.0f].CGColor;
            box.lineWidth = 2.0f;
            applyShadowToLayer(box, 1.8f);
        }
        if ([boxBot isKindOfClass:[CAShapeLayer class]]) {
            boxBot.strokeColor = [UIColor colorWithRed:1.0f green:0.83f blue:0.23f alpha:1.0f].CGColor;
            boxBot.lineWidth = 1.6f;
            applyShadowToLayer(boxBot, 1.5f);
        }
        if ([boxKnock isKindOfClass:[CAShapeLayer class]]) {
            boxKnock.strokeColor = [UIColor colorWithRed:1.0f green:0.55f blue:0.0f alpha:1.0f].CGColor;
            boxKnock.lineWidth = 1.6f;
            applyShadowToLayer(boxKnock, 1.5f);
        }
        if ([bone isKindOfClass:[CAShapeLayer class]]) {
            bone.strokeColor = [UIColor colorWithRed:0.40f green:0.97f blue:1.0f alpha:0.95f].CGColor;
            bone.lineWidth = 1.5f;
            applyShadowToLayer(bone, 1.4f);
        }
        if ([boneBot isKindOfClass:[CAShapeLayer class]]) {
            boneBot.strokeColor = [UIColor colorWithRed:1.0f green:0.88f blue:0.40f alpha:0.90f].CGColor;
            boneBot.lineWidth = 1.2f;
        }
        if ([boneKnock isKindOfClass:[CAShapeLayer class]]) {
            boneKnock.strokeColor = [UIColor colorWithRed:1.0f green:0.65f blue:0.20f alpha:0.90f].CGColor;
            boneKnock.lineWidth = 1.2f;
        }
        if ([snap isKindOfClass:[CAShapeLayer class]]) {
            snap.strokeColor = [UIColor colorWithRed:0.0f green:0.94f blue:1.0f alpha:0.50f].CGColor;
            snap.lineWidth = 1.0f;
        }
        if ([snapBot isKindOfClass:[CAShapeLayer class]]) {
            snapBot.strokeColor = [UIColor colorWithRed:1.0f green:0.83f blue:0.23f alpha:0.28f].CGColor;
            snapBot.lineWidth = 0.8f;
        }
        if ([snapKnock isKindOfClass:[CAShapeLayer class]]) {
            snapKnock.strokeColor = [UIColor colorWithRed:1.0f green:0.55f blue:0.0f alpha:0.40f].CGColor;
            snapKnock.lineWidth = 0.85f;
        }
        if ([textPool isKindOfClass:[NSArray class]]) {
            CGFloat scale = UIScreen.mainScreen.scale;
            CGColorRef pillBg = [UIColor colorWithRed:0.04f green:0.05f blue:0.08f alpha:0.74f].CGColor;
            for (id item in textPool) {
                if ([item isKindOfClass:[CATextLayer class]]) {
                    CATextLayer *tl = (CATextLayer *)item;
                    tl.contentsScale = scale;
                    tl.backgroundColor = pillBg;
                    tl.cornerRadius = 4.0f;
                    tl.foregroundColor = UIColor.whiteColor.CGColor;
                    applyShadowToLayer(tl, 1.2f);
                }
            }
        }
    } @catch (NSException *e) {}
}

static void swizzled_ESP_configureRenderingLayers(id self, SEL _cmd) {
    if (gOrigESPConfigLayers) ((void (*)(id, SEL))gOrigESPConfigLayers)(self, _cmd);
    applyRootESPAndFovOnESPView((UIView *)self);
}

static void swizzled_ESP_updateFrame(id self, SEL _cmd) {
    if (gOrigESPUpdateFrame) ((void (*)(id, SEL))gOrigESPUpdateFrame)(self, _cmd);
    __weak UIView *weakView = (UIView *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *v = weakView;
        if (!v) return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        applyRootESPAndFovOnESPView(v);
        [CATransaction commit];
    });
}

@interface AimTargetSettingsSheetVC : UIViewController
@end

@implementation AimTargetSettingsSheetVC {
    UILabel *_statusLbl;
    UILabel *_fovLbl;
    UILabel *_smoothLbl;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.13 alpha:1.0];
    self.title = @"Aim Target & ESP Pro";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"Đóng" style:UIBarButtonItemStyleDone target:self action:@selector(closeTapped)];

    UIScrollView *sc = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    sc.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:sc];

    AimTargetEngine *at = [AimTargetEngine shared];
    CGFloat w = self.view.bounds.size.width;
    CGFloat y = 14;

    _statusLbl = [[UILabel alloc] initWithFrame:CGRectMake(16, y, w - 32, 36)];
    _statusLbl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _statusLbl.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightSemibold];
    _statusLbl.textColor = [UIColor colorWithRed:0.35 green:0.95 blue:1.0 alpha:1.0];
    _statusLbl.numberOfLines = 2;
    [sc addSubview:_statusLbl];
    y += 42;

    NSArray *rows = @[
        @{@"t": @"Bật Aim Target (Khóa mượt)", @"v": @(at.enabled), @"tag": @101},
        @{@"t": @"Hiện vòng FOV Aim Target", @"v": @(at.showFovCircle), @"tag": @105},
        @{@"t": @"ESP Pro Style (Đậm, rõ, có bóng)", @"v": @(at.espProStyle), @"tag": @106},
        @{@"t": @"Chỉ khóa khi bắn / ngắm", @"v": @(at.onlyWhenFiringOrScoping), @"tag": @103},
    ];
    for (NSDictionary *r in rows) {
        UIView *box = [[UIView alloc] initWithFrame:CGRectMake(14, y, w - 28, 44)];
        box.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        box.backgroundColor = [UIColor colorWithRed:0.13 green:0.14 blue:0.19 alpha:1.0];
        box.layer.cornerRadius = 10;
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 0, w - 104, 44)];
        lbl.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
        lbl.textColor = UIColor.whiteColor;
        lbl.text = r[@"t"];
        [box addSubview:lbl];
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [r[@"v"] boolValue];
        sw.tag = [r[@"tag"] integerValue];
        sw.center = CGPointMake(box.bounds.size.width - 38, 22);
        sw.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
        [sw addTarget:self action:@selector(onSw:) forControlEvents:UIControlEventValueChanged];
        [box addSubview:sw];
        [sc addSubview:box];
        y += 50;
    }

    UISegmentedControl *boneSeg = [[UISegmentedControl alloc] initWithItems:@[@"Đầu (0x720)", @"Cổ (0x728)", @"Ngực (0x758)"]];
    boneSeg.frame = CGRectMake(14, y + 4, w - 28, 34);
    boneSeg.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    boneSeg.selectedSegmentIndex = at.targetBone;
    [boneSeg addTarget:self action:@selector(onBone:) forControlEvents:UIControlEventValueChanged];
    [sc addSubview:boneSeg];
    y += 48;

    _fovLbl = [[UILabel alloc] initWithFrame:CGRectMake(16, y, w - 32, 20)];
    _fovLbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    _fovLbl.textColor = UIColor.whiteColor;
    [sc addSubview:_fovLbl];
    UISlider *slFov = [[UISlider alloc] initWithFrame:CGRectMake(14, y + 20, w - 28, 30)];
    slFov.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    slFov.minimumValue = 5; slFov.maximumValue = 90; slFov.value = at.fovDegrees; slFov.tag = 201;
    [slFov addTarget:self action:@selector(onSl:) forControlEvents:UIControlEventValueChanged];
    [sc addSubview:slFov];
    y += 56;

    _smoothLbl = [[UILabel alloc] initWithFrame:CGRectMake(16, y, w - 32, 20)];
    _smoothLbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    _smoothLbl.textColor = UIColor.whiteColor;
    [sc addSubview:_smoothLbl];
    UISlider *slSm = [[UISlider alloc] initWithFrame:CGRectMake(14, y + 20, w - 28, 30)];
    slSm.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    slSm.minimumValue = 0.05f; slSm.maximumValue = 0.74f; slSm.value = at.smoothness; slSm.tag = 203;
    [slSm addTarget:self action:@selector(onSl:) forControlEvents:UIControlEventValueChanged];
    [sc addSubview:slSm];
    y += 60;

    UIButton *btnReset = [UIButton buttonWithType:UIButtonTypeSystem];
    btnReset.frame = CGRectMake(14, y, w - 28, 42);
    btnReset.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    btnReset.backgroundColor = [UIColor colorWithRed:0.74 green:0.18 blue:0.22 alpha:1.0];
    btnReset.layer.cornerRadius = 10;
    [btnReset setTitle:@"Reset Acc Khách (Sao lưu & Xóa guest*.dat)" forState:UIControlStateNormal];
    [btnReset setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    btnReset.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    [btnReset addTarget:self action:@selector(onReset) forControlEvents:UIControlEventTouchUpInside];
    [sc addSubview:btnReset];
    sc.contentSize = CGSizeMake(w, y + 64);
    [self refresh];
}

- (void)refresh {
    AimTargetEngine *at = [AimTargetEngine shared];
    _statusLbl.text = [NSString stringWithFormat:@"Trạng thái: %@", at.liveStatus];
    _fovLbl.text = [NSString stringWithFormat:@"FOV Aim Target: %.0f°", at.fovDegrees];
    _smoothLbl.text = [NSString stringWithFormat:@"Độ mượt SLERP: %.2f", at.smoothness];
}
- (void)onSw:(UISwitch *)sw {
    AimTargetEngine *at = [AimTargetEngine shared];
    if (sw.tag == 101) at.enabled = sw.isOn;
    else if (sw.tag == 105) at.showFovCircle = sw.isOn;
    else if (sw.tag == 106) at.espProStyle = sw.isOn;
    else if (sw.tag == 103) at.onlyWhenFiringOrScoping = sw.isOn;
    [at saveSettings]; [self refresh];
}
- (void)onBone:(UISegmentedControl *)seg {
    [AimTargetEngine shared].targetBone = (AimTargetBone)seg.selectedSegmentIndex;
    [[AimTargetEngine shared] saveSettings]; [self refresh];
}
- (void)onSl:(UISlider *)sl {
    AimTargetEngine *at = [AimTargetEngine shared];
    if (sl.tag == 201) at.fovDegrees = sl.value;
    else if (sl.tag == 203) at.smoothness = sl.value;
    [at saveSettings]; [self refresh];
}
- (void)onReset {
    GuestResetResult *r = [GuestResetManager resetFreeFireGuestAccount];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Reset Acc Khách" message:r.summary preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)closeTapped { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

// Native Aim Target UI handler inside Mindze's ModMenuViewController (Floating HUD)
@interface NativeAimMenuTarget : NSObject
+ (instancetype)shared;
- (void)attachToModMenu:(id)menuVC;
- (BOOL)handleTouchInModMenu:(id)menuVC viewPoint:(CGPoint)pt phase:(NSInteger)phase;
- (void)openSheetFromVC:(UIViewController *)vc;
@end

@implementation NativeAimMenuTarget

+ (instancetype)shared {
    static NativeAimMenuTarget *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [[NativeAimMenuTarget alloc] init]; });
    return inst;
}

- (void)openSheetFromSender:(id)sender {
    UIWindow *w = UIApplication.sharedApplication.windows.firstObject;
    UIViewController *top = w.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top) return;
    [self openSheetFromVC:top];
}

- (void)openSheetFromVC:(UIViewController *)vc {
    if (!vc) return;
    AimTargetSettingsSheetVC *sheet = [[AimTargetSettingsSheetVC alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:sheet];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [vc presentViewController:nav animated:YES completion:nil];
}

- (void)refreshLabels {
    AimTargetEngine *at = [AimTargetEngine shared];
    if (gNativeAimStatusLbl) gNativeAimStatusLbl.text = [NSString stringWithFormat:@"Trạng thái: %@", at.liveStatus];
    if (gNativeFovLbl) gNativeFovLbl.text = [NSString stringWithFormat:@"FOV Aim Target: %.0f°", at.fovDegrees];
    if (gNativeSmoothLbl) gNativeSmoothLbl.text = [NSString stringWithFormat:@"Độ mượt SLERP: %.2f", at.smoothness];
}

- (void)onSwitch:(UISwitch *)sw {
    AimTargetEngine *at = [AimTargetEngine shared];
    if (sw.tag == 101) at.enabled = sw.isOn;
    else if (sw.tag == 105) at.showFovCircle = sw.isOn;
    else if (sw.tag == 106) at.espProStyle = sw.isOn;
    else if (sw.tag == 103) at.onlyWhenFiringOrScoping = sw.isOn;
    [at saveSettings];
    [self refreshLabels];
}

- (void)onBone:(UISegmentedControl *)seg {
    AimTargetEngine *at = [AimTargetEngine shared];
    at.targetBone = (AimTargetBone)seg.selectedSegmentIndex;
    [at saveSettings];
    [self refreshLabels];
}

- (void)onSlider:(UISlider *)sl {
    AimTargetEngine *at = [AimTargetEngine shared];
    if (sl.tag == 201) at.fovDegrees = sl.value;
    else if (sl.tag == 203) at.smoothness = sl.value;
    [at saveSettings];
    [self refreshLabels];
}

- (void)onResetGuest {
    GuestResetResult *r = [GuestResetManager resetFreeFireGuestAccount];
    if (gNativeAimStatusLbl) gNativeAimStatusLbl.text = r.summary;
}

- (void)attachToModMenu:(id)menuVC {
    UIScrollView *scroll = nil;
    UIView *container = nil;
    @try {
        scroll = [menuVC valueForKey:@"contentScrollView"];
        container = [menuVC valueForKey:@"contentContainer"];
    } @catch (NSException *e) { return; }
    if (![scroll isKindOfClass:[UIScrollView class]] || ![container isKindOfClass:[UIView class]]) return;

    [gInjectedAimSection removeFromSuperview];
    [container layoutIfNeeded];
    CGFloat w = container.bounds.size.width > 100 ? container.bounds.size.width : scroll.bounds.size.width;
    if (w < 120) w = 300;

    CGFloat maxY = 0;
    for (UIView *sub in container.subviews) {
        if (sub != gInjectedAimSection) maxY = MAX(maxY, CGRectGetMaxY(sub.frame));
    }
    CGFloat startY = maxY + 12;
    CGFloat cardH = 376;

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(8, startY, w - 16, cardH)];
    card.backgroundColor = [UIColor colorWithRed:0.10 green:0.11 blue:0.16 alpha:0.95];
    card.layer.cornerRadius = 12;
    card.layer.borderWidth = 1.0f;
    card.layer.borderColor = [UIColor colorWithRed:0.0f green:0.85f blue:0.95f alpha:0.45f].CGColor;
    gInjectedAimSection = card;

    AimTargetEngine *at = [AimTargetEngine shared];
    CGFloat cw = card.bounds.size.width;
    CGFloat y = 10;

    UILabel *hdr = [[UILabel alloc] initWithFrame:CGRectMake(12, y, cw - 24, 20)];
    hdr.font = [UIFont boldSystemFontOfSize:13];
    hdr.textColor = [UIColor colorWithRed:0.25 green:0.95 blue:1.0 alpha:1.0];
    hdr.text = @"AIM TARGET ĐỘC LẬP & ESP PRO";
    [card addSubview:hdr];
    y += 22;

    gNativeAimStatusLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, y, cw - 24, 18)];
    gNativeAimStatusLbl.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightMedium];
    gNativeAimStatusLbl.textColor = [UIColor colorWithRed:0.55 green:1.0 blue:0.65 alpha:1.0];
    [card addSubview:gNativeAimStatusLbl];
    y += 22;

    NSArray *switches = @[
        @{@"t": @"Bật Aim Target (Khóa mượt)", @"v": @(at.enabled), @"tag": @101},
        @{@"t": @"Hiện vòng FOV Aim Target", @"v": @(at.showFovCircle), @"tag": @105},
        @{@"t": @"ESP Pro Style (Đậm, rõ, có bóng)", @"v": @(at.espProStyle), @"tag": @106},
        @{@"t": @"Chỉ khóa khi bắn / ngắm", @"v": @(at.onlyWhenFiringOrScoping), @"tag": @103},
    ];
    for (NSDictionary *item in switches) {
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(12, y, cw - 80, 32)];
        lbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
        lbl.textColor = UIColor.whiteColor;
        lbl.text = item[@"t"];
        [card addSubview:lbl];

        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [item[@"v"] boolValue];
        sw.tag = [item[@"tag"] integerValue];
        sw.transform = CGAffineTransformMakeScale(0.85, 0.85);
        sw.center = CGPointMake(cw - 36, y + 16);
        [sw addTarget:self action:@selector(onSwitch:) forControlEvents:UIControlEventValueChanged];
        [card addSubview:sw];
        y += 34;
    }

    UISegmentedControl *boneSeg = [[UISegmentedControl alloc] initWithItems:@[@"Đầu", @"Cổ", @"Ngực"]];
    boneSeg.frame = CGRectMake(12, y + 2, cw - 24, 30);
    boneSeg.selectedSegmentIndex = at.targetBone;
    [boneSeg addTarget:self action:@selector(onBone:) forControlEvents:UIControlEventValueChanged];
    [card addSubview:boneSeg];
    y += 38;

    gNativeFovLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, y, cw - 24, 16)];
    gNativeFovLbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    gNativeFovLbl.textColor = [UIColor colorWithWhite:0.88 alpha:1];
    [card addSubview:gNativeFovLbl];
    UISlider *slFov = [[UISlider alloc] initWithFrame:CGRectMake(12, y + 16, cw - 24, 26)];
    slFov.minimumValue = 5; slFov.maximumValue = 90; slFov.value = at.fovDegrees; slFov.tag = 201;
    [slFov addTarget:self action:@selector(onSlider:) forControlEvents:UIControlEventValueChanged];
    [card addSubview:slFov];
    y += 46;

    gNativeSmoothLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, y, cw - 24, 16)];
    gNativeSmoothLbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    gNativeSmoothLbl.textColor = [UIColor colorWithWhite:0.88 alpha:1];
    [card addSubview:gNativeSmoothLbl];
    UISlider *slSmooth = [[UISlider alloc] initWithFrame:CGRectMake(12, y + 16, cw - 24, 26)];
    slSmooth.minimumValue = 0.05f; slSmooth.maximumValue = 0.74f; slSmooth.value = at.smoothness; slSmooth.tag = 203;
    [slSmooth addTarget:self action:@selector(onSlider:) forControlEvents:UIControlEventValueChanged];
    [card addSubview:slSmooth];
    y += 48;

    UIButton *btnReset = [UIButton buttonWithType:UIButtonTypeSystem];
    btnReset.frame = CGRectMake(12, y, cw - 24, 32);
    btnReset.backgroundColor = [UIColor colorWithRed:0.74 green:0.18 blue:0.22 alpha:1.0];
    btnReset.layer.cornerRadius = 8;
    [btnReset setTitle:@"Reset Acc Khách (Sao lưu & Xóa guest*.dat)" forState:UIControlStateNormal];
    [btnReset setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    btnReset.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    [btnReset addTarget:self action:@selector(onResetGuest) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:btnReset];

    [container addSubview:card];
    CGRect cf = container.frame;
    cf.size.height = MAX(cf.size.height, CGRectGetMaxY(card.frame) + 16);
    container.frame = cf;
    scroll.contentSize = CGSizeMake(scroll.contentSize.width, cf.size.height);
    [self refreshLabels];
}

- (BOOL)handleTouchInModMenu:(id)menuVC viewPoint:(CGPoint)pt phase:(NSInteger)phase {
    if (!gInjectedAimSection || !gInjectedAimSection.superview || gInjectedAimSection.hidden) return NO;
    UIView *rootView = [menuVC valueForKey:@"view"];
    if (!rootView) return NO;
    CGPoint ptInCard = [gInjectedAimSection convertPoint:pt fromView:rootView];
    if (!CGRectContainsPoint(gInjectedAimSection.bounds, ptInCard)) return NO;

    for (UIView *sub in gInjectedAimSection.subviews) {
        if ([sub isKindOfClass:[UISlider class]] && CGRectContainsPoint(CGRectInset(sub.frame, -8, -10), ptInCard)) {
            if (phase == 0 || phase == 1) {
                UISlider *sl = (UISlider *)sub;
                CGFloat ratio = fminf(fmaxf((ptInCard.x - sl.frame.origin.x) / MAX(sl.frame.size.width, 1.0f), 0.0f), 1.0f);
                sl.value = sl.minimumValue + ratio * (sl.maximumValue - sl.minimumValue);
                [self onSlider:sl];
                return YES;
            }
        }
        if (phase == 0 && CGRectContainsPoint(CGRectInset(sub.frame, -8, -6), ptInCard)) {
            if ([sub isKindOfClass:[UISwitch class]]) {
                UISwitch *sw = (UISwitch *)sub;
                [sw setOn:!sw.isOn animated:YES];
                [self onSwitch:sw];
                return YES;
            } else if ([sub isKindOfClass:[UISegmentedControl class]]) {
                UISegmentedControl *seg = (UISegmentedControl *)sub;
                NSInteger idx = (NSInteger)(((ptInCard.x - seg.frame.origin.x) / MAX(seg.frame.size.width, 1.0f)) * seg.numberOfSegments);
                if (idx >= 0 && idx < (NSInteger)seg.numberOfSegments) {
                    seg.selectedSegmentIndex = idx;
                    [self onBone:seg];
                    return YES;
                }
            } else if ([sub isKindOfClass:[UIButton class]]) {
                [self onResetGuest];
                return YES;
            }
        }
    }
    return NO;
}

@end

static void swizzled_ModMenu_loadTabContent(id self, SEL _cmd, NSInteger tabIdx) {
    if (gOrigModMenuLoadTab) ((void (*)(id, SEL, NSInteger))gOrigModMenuLoadTab)(self, _cmd, tabIdx);
    if (tabIdx == 1 || tabIdx == 0) {
        __weak id weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            id s = weakSelf;
            if (s) [[NativeAimMenuTarget shared] attachToModMenu:s];
        });
    }
}

static BOOL swizzled_ModMenu_handleTouch(id self, SEL _cmd, CGPoint pt, NSInteger phase, NSInteger pointerId) {
    if ([[NativeAimMenuTarget shared] handleTouchInModMenu:self viewPoint:pt phase:phase]) {
        return YES;
    }
    return gOrigModMenuTouch
        ? ((BOOL (*)(id, SEL, CGPoint, NSInteger, NSInteger))gOrigModMenuTouch)(self, _cmd, pt, phase, pointerId)
        : NO;
}

static void swizzled_ESPAim_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gOrigESPAimAppear) ((void (*)(id, SEL, BOOL))gOrigESPAimAppear)(self, _cmd, animated);
    UIViewController *vc = (UIViewController *)self;
    if (![vc isKindOfClass:[UIViewController class]]) return;
    vc.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"Aim Target"
                                         style:UIBarButtonItemStyleDone
                                        target:[NativeAimMenuTarget shared]
                                        action:@selector(openSheetFromSender:)];
}

static void installHooks(void) {
    Class espCls = NSClassFromString(@"ESP_View");
    if (espCls) {
        Method mCfg = class_getInstanceMethod(espCls, sel_registerName("configureRenderingLayers"));
        if (mCfg) gOrigESPConfigLayers = method_setImplementation(mCfg, (IMP)swizzled_ESP_configureRenderingLayers);
        Method mUpd = class_getInstanceMethod(espCls, sel_registerName("updateFrame"));
        if (mUpd) gOrigESPUpdateFrame = method_setImplementation(mUpd, (IMP)swizzled_ESP_updateFrame);
    }

    Class menuCls = NSClassFromString(@"ModMenuViewController");
    if (menuCls) {
        Method mTab = class_getInstanceMethod(menuCls, sel_registerName("loadTabContent:"));
        if (mTab) gOrigModMenuLoadTab = method_setImplementation(mTab, (IMP)swizzled_ModMenu_loadTabContent);
        Method mTouch = class_getInstanceMethod(menuCls, sel_registerName("handleTouchAtViewPoint:phase:pointerId:"));
        if (mTouch) gOrigModMenuTouch = method_setImplementation(mTouch, (IMP)swizzled_ModMenu_handleTouch);
    }

    Class espAimVC = NSClassFromString(@"ESPAimViewController");
    if (espAimVC) {
        Method mApp = class_getInstanceMethod(espAimVC, sel_registerName("viewDidAppear:"));
        if (mApp) gOrigESPAimAppear = method_setImplementation(mApp, (IMP)swizzled_ESPAim_viewDidAppear);
    }

    Method mLbl = class_getInstanceMethod([UILabel class], @selector(setText:));
    if (mLbl) gOrigLabelSetText = method_setImplementation(mLbl, (IMP)swizzled_UILabel_setText);
    Method mSeg = class_getInstanceMethod([UISegmentedControl class], @selector(initWithItems:));
    if (mSeg) gOrigSegInitWithItems = method_setImplementation(mSeg, (IMP)swizzled_UISeg_initWithItems);
}

__attribute__((constructor))
static void SkinModPluginEntry(void) {
    installHooks();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [AimTargetEngine shared];
    });
}

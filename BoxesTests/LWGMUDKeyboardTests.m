//
//  LWGMUDKeyboardTests.m
//  BoxesTests
//
//  Verifies the game-style (GMUD) keyboard layout and the 切换 flow for all
//  three machines, especially BBK4980 whose keycodes differ from NC1020/NC3000.
//

#import <XCTest/XCTest.h>
#import "LWGMUDKeyboardView.h"
#import "LWGMUDBBK4980KeyboardView.h"
#import "LWGMUDNC1020KeyboardView.h"
#import "LWWQXGMUDScreenView.h"
#import "LWWQXDefaultScreenView.h"
#import "LWWQXRootViewController.h"
#import "LWWQXArchive.h"
#import "LWEmulationRunner.h"
#import "LWKeyItem.h"
#import "LWAutolayout.h"
#import "LWDisplaySettings.h"
#import "LWAboutViewController.h"
#import "LWGMUDDisplayOptionsViewController.h"

@interface LWGMUDTestDelegate : NSObject <LWKeyboardViewDelegate>
@property (nonatomic, strong) NSMutableArray<NSNumber *> *downCodes;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *upCodes;
@end

@implementation LWGMUDTestDelegate

- (instancetype)init {
    if (self = [super init]) {
        _downCodes = [NSMutableArray array];
        _upCodes = [NSMutableArray array];
    }
    return self;
}

- (void)keyboardView:(LWKeyboardView *)view didKeydown:(NSInteger)keyCode {
    [self.downCodes addObject:@(keyCode)];
}

- (void)keyboardView:(LWKeyboardView *)view didKeyup:(NSInteger)keyCode {
    [self.upCodes addObject:@(keyCode)];
}

@end

@interface LWGMUDKeyboardTests : XCTestCase
@property (nonatomic, strong) UIWindow *window;
@end

@implementation LWGMUDKeyboardTests

- (void)setUp {
    [super setUp];
    [[LWDisplaySettings sharedManager] setGmudLCDScale:LWGMUDMaxLCDScale];
    [[LWDisplaySettings sharedManager] setGmudLCDDoubleTapEnabled:YES];
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    [self.window makeKeyAndVisible];
}

- (void)tearDown {
    [LWEmulationRunner stopAllActiveRunners];
    [[LWDisplaySettings sharedManager] setGmudLCDScale:LWGMUDMaxLCDScale];
    [[LWDisplaySettings sharedManager] setGmudLCDDoubleTapEnabled:YES];
    self.window.hidden = YES;
    self.window.rootViewController = nil;
    self.window = nil;
    [super tearDown];
}

- (NSArray<NSNumber *> *)buttonTagsInView:(UIView *)view {
    NSMutableArray<NSNumber *> *tags = [NSMutableArray array];
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UIButton class]]) {
            [tags addObject:@(sub.tag)];
        }
        [tags addObjectsFromArray:[self buttonTagsInView:sub]];
    }
    return tags;
}

- (UIButton *)buttonWithTag:(NSInteger)tag inView:(UIView *)view {
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UIButton class]] && sub.tag == tag) return (UIButton *)sub;
        UIButton *found = [self buttonWithTag:tag inView:sub];
        if (found) return found;
    }
    return nil;
}

- (UIView *)viewOfClass:(Class)cls inView:(UIView *)view {
    if ([view isKindOfClass:cls]) return view;
    for (UIView *sub in view.subviews) {
        UIView *found = [self viewOfClass:cls inView:sub];
        if (found) return found;
    }
    return nil;
}

- (UIView *)viewWithAccessibilityIdentifier:(NSString *)identifier inView:(UIView *)view {
    if ([view.accessibilityIdentifier isEqualToString:identifier]) return view;
    for (UIView *sub in view.subviews) {
        UIView *found = [self viewWithAccessibilityIdentifier:identifier inView:sub];
        if (found) return found;
    }
    return nil;
}

- (BOOL)hasAmbiguousLayoutInView:(UIView *)view {
    if (view.hasAmbiguousLayout) return YES;
    for (UIView *sub in view.subviews) {
        if ([self hasAmbiguousLayoutInView:sub]) return YES;
    }
    return NO;
}

- (void)testKeyboardFactoryPicksMachineSpecificClass {
    XCTAssertTrue([[LWGMUDKeyboardView keyboardWithMachine:0 frame:CGRectZero] isKindOfClass:[LWGMUDNC1020KeyboardView class]]);
    XCTAssertTrue([[LWGMUDKeyboardView keyboardWithMachine:1 frame:CGRectZero] isKindOfClass:[LWGMUDNC1020KeyboardView class]]);
    XCTAssertTrue([[LWGMUDKeyboardView keyboardWithMachine:2 frame:CGRectZero] isKindOfClass:[LWGMUDBBK4980KeyboardView class]]);
}

- (void)testBK4980GMUDKeycodesMatchCoreEnum {
    LWGMUDKeyboardView *keyboard = [LWGMUDKeyboardView keyboardWithMachine:2 frame:CGRectZero];
    NSSet<NSNumber *> *tags = [NSSet setWithArray:[self buttonTagsInView:keyboard]];
    NSArray<NSNumber *> *expectedCodes = @[
        @(0x35), @(0x38), @(0x37), @(0x39),   // 上/下/左/右
        @(0x2F), @(0x2E),                     // 输入/跳出
        @(0x3A), @(0x3B),                     // PgUp/PgDn
        @(0x00),                              // 电源 (KEY_ON_OFF)
        @(kWQXCustomKeyCodeSave), @(kWQXCustomKeyCodeSwitch)
    ];
    NSSet<NSNumber *> *expected = [NSSet setWithArray:expectedCodes];
    XCTAssertEqualObjects(tags, expected);
    XCTAssertEqual(tags.count, 11);
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    [self collectButtonsInView:keyboard into:buttons];
    for (UIButton *button in buttons) {
        XCTAssertGreaterThan([button titleForState:UIControlStateNormal].length, 0,
                             @"no empty placeholder buttons");
    }
}

- (void)collectButtonsInView:(UIView *)view into:(NSMutableArray<UIButton *> *)buttons {
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UIButton class]]) [buttons addObject:(UIButton *)sub];
        [self collectButtonsInView:sub into:buttons];
    }
}

/// Right-panel buttons in visual order (row-major) as "title@keycode" strings.
- (NSArray<NSString *> *)rightPanelSignaturesInView:(UIView *)view {
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    [self collectButtonsInView:view into:buttons];
    CGFloat midX = CGRectGetWidth(view.bounds) / 2.0;
    NSArray<UIButton *> *right = [buttons filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(UIButton *b, id bindings) {
            (void)bindings;
            return ([view convertPoint:b.center fromView:b.superview].x > midX
                    && ![b.accessibilityIdentifier hasPrefix:@"gmud.lcd."]
                    && ![b.accessibilityIdentifier hasPrefix:@"gmud.corner."]);
        }]];
    NSArray<UIButton *> *sorted = [right sortedArrayUsingComparator:^NSComparisonResult(UIButton *a, UIButton *b) {
        CGPoint ca = [view convertPoint:a.center fromView:a.superview];
        CGPoint cb = [view convertPoint:b.center fromView:b.superview];
        if (fabs(ca.y - cb.y) > 1.0) return ca.y < cb.y ? NSOrderedAscending : NSOrderedDescending;
        if (fabs(ca.x - cb.x) > 1.0) return ca.x < cb.x ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSMutableArray<NSString *> *sigs = [NSMutableArray array];
    for (UIButton *b in sorted) {
        [sigs addObject:[NSString stringWithFormat:@"%@@%zd", [b titleForState:UIControlStateNormal], b.tag]];
    }
    return sigs;
}

- (void)testNC3000GMUDLayoutMatchesNC1020 {
    NSArray<NSNumber *> *sharedCodes = @[
        @(0x1A), @(0x1B), @(0x3F), @(0x1F),
        @(0x1D), @(0x3B), @(0x13), @(0x10),
        @(kWQXCustomKeyCodeSave), @(kWQXCustomKeyCodeSwitch)
    ];
    LWGMUDKeyboardView *nc1020 = [LWGMUDKeyboardView keyboardWithMachine:0 frame:CGRectZero];
    LWGMUDKeyboardView *nc3000 = [LWGMUDKeyboardView keyboardWithMachine:1 frame:CGRectZero];
    NSSet<NSNumber *> *expected1020 = [NSSet setWithArray:[sharedCodes arrayByAddingObject:@(0x0F)]];
    NSSet<NSNumber *> *expected3000 = [NSSet setWithArray:
        [sharedCodes arrayByAddingObject:@(kWQXNC3000KeyPower)]];
    XCTAssertEqualObjects([NSSet setWithArray:[self buttonTagsInView:nc1020]], expected1020);
    XCTAssertEqualObjects([NSSet setWithArray:[self buttonTagsInView:nc3000]], expected3000);

    // Labels and visual order must align too: (返回/飞行) above (确定/菜单).
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 400, 200)];
    for (LWGMUDKeyboardView *kb in @[nc1020, nc3000]) {
        kb.frame = container.bounds;
        [container addSubview:kb];
    }
    [container layoutIfNeeded];
    NSArray<NSString *> *nc1020Right = [self rightPanelSignaturesInView:nc1020];
    NSArray<NSString *> *nc3000Right = [self rightPanelSignaturesInView:nc3000];
    NSArray<NSString *> *expectedRight = @[
        [NSString stringWithFormat:@"返回@%zd", (NSInteger)0x3B],
        [NSString stringWithFormat:@"飞行@%zd", (NSInteger)0x10],
        [NSString stringWithFormat:@"确定@%zd", (NSInteger)0x1D],
        [NSString stringWithFormat:@"菜单@%zd", (NSInteger)0x13]
    ];
    XCTAssertEqualObjects(nc1020Right, expectedRight);
    XCTAssertEqualObjects(nc3000Right, nc1020Right);
}

- (void)testBK4980GMUDScreenViewLayoutAndKeyForwarding {
    LWGMUDTestDelegate *delegate = [[LWGMUDTestDelegate alloc] init];
    LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:CGRectZero
                                                                      style:LWScreenStylePortrait
                                                                    machine:2
                                                                   delegate:delegate];
    [self.window addSubview:screen];
    [screen lw_makeConstraints:^(LWConstraintMaker *make) {
        make.edges.equalTo(self.window);
    }];
    [self.window layoutIfNeeded];

    XCTAssertFalse([self hasAmbiguousLayoutInView:screen], @"GMUD layout must be unambiguous");
    CGFloat ratio = screen.lcdView.bounds.size.height / MAX(screen.lcdView.bounds.size.width, 1.0);
    XCTAssertEqualWithAccuracy(ratio, 96.0 / 159.0, 0.01, @"4980 LCD must keep 159x96 aspect");

    // Round gmud_arrow_btn_* backgrounds must stay close to square.
    for (NSNumber *tag in @[@(0x2F), @(0x2E), @(0x3A), @(0x3B)]) {
        UIButton *btn = [self buttonWithTag:tag.integerValue inView:screen];
        XCTAssertNotNil(btn, @"missing 4980 GMUD button %@", tag);
        CGFloat w = btn.bounds.size.width;
        CGFloat h = btn.bounds.size.height;
        XCTAssertGreaterThan(w, 0);
        XCTAssertEqualWithAccuracy(w / MAX(h, 1.0), 1.0, 0.1,
                                   @"4980 GMUD button %@ should be near square, got %.1fx%.1f", tag, w, h);
    }

    // 2x2 display order: (返回, PgUp) above (确定, PgDn).
    NSArray<NSString *> *expectedRight = @[
        [NSString stringWithFormat:@"返回@%zd", (NSInteger)0x2E],
        [NSString stringWithFormat:@"PgUp@%zd", (NSInteger)0x3A],
        [NSString stringWithFormat:@"确定@%zd", (NSInteger)0x2F],
        [NSString stringWithFormat:@"PgDn@%zd", (NSInteger)0x3B]
    ];
    XCTAssertEqualObjects([self rightPanelSignaturesInView:screen], expectedRight);

    // 4980 keys must forward verbatim — no NC1020 0x30 (digit 9) injection.
    [screen keyboardView:nil didKeydown:0x35];
    [screen keyboardView:nil didKeyup:0x35];
    [screen keyboardView:nil didKeydown:0x3A];
    [screen keyboardView:nil didKeyup:0x3A];
    XCTAssertEqualObjects(delegate.downCodes, (@[@(0x35), @(0x3A)]));
    XCTAssertEqualObjects(delegate.upCodes, (@[@(0x35), @(0x3A)]));

    // NC1020 still gets the 0x30 speed-up key alongside its direction key.
    LWGMUDTestDelegate *nc1020Delegate = [[LWGMUDTestDelegate alloc] init];
    LWWQXGMUDScreenView *nc1020Screen = [[LWWQXGMUDScreenView alloc] initWithFrame:CGRectZero
                                                                             style:LWScreenStylePortrait
                                                                           machine:0
                                                                          delegate:nc1020Delegate];
    [nc1020Screen keyboardView:nil didKeydown:0x1A];
    XCTAssertEqualObjects(nc1020Delegate.downCodes, (@[@(0x30), @(0x1A)]));
}

/// On a 320pt-wide phone, 3x2 cells are ~33.6pt; Latin titles like PgUp/PgDn
/// must shrink to fit instead of being truncated.
- (void)testBK4980GMUDCompactScreenLabelsFitButtons {
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 568)];
    LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:container.bounds
                                                                      style:LWScreenStylePortrait
                                                                    machine:2
                                                                   delegate:[[LWGMUDTestDelegate alloc] init]];
    [container addSubview:screen];
    [container layoutIfNeeded];

    for (NSNumber *tag in @[@(0x2E), @(0x3A), @(0x2F), @(0x3B), @(0x00),
                            @(kWQXCustomKeyCodeSwitch), @(kWQXCustomKeyCodeSave)]) {
        UIButton *btn = [self buttonWithTag:tag.integerValue inView:screen];
        XCTAssertNotNil(btn, @"missing 4980 GMUD button %@", tag);
        NSString *title = [btn titleForState:UIControlStateNormal];
        CGFloat textWidth = [title sizeWithAttributes:@{NSFontAttributeName: btn.titleLabel.font}].width;
        XCTAssertLessThanOrEqual(textWidth, btn.bounds.size.width - 2.0,
                                 @"%@ label (%.1fpt) overflows its %.1fpt button on a 320pt screen",
                                 title, textWidth, btn.bounds.size.width);
        if ([title isEqualToString:@"PgUp"] || [title isEqualToString:@"PgDn"]) {
            XCTAssertLessThan(btn.titleLabel.font.pointSize, 14.0,
                              @"%@ should scale down on a 320pt screen", title);
            XCTAssertGreaterThanOrEqual(btn.titleLabel.font.pointSize, 10.0,
                                        @"%@ font must stay legible", title);
        }
    }
}

/// Game keys should be comfortably tappable in a typical iPhone landscape
/// safe area (~694x353), stay close to round, and never escape the view even
/// on narrow or unusually short containers.  Corner/panel overlap is covered
/// by the corner-button tests below.
- (void)testGMUDButtonsStayLargeRoundAndWithinBounds {
    NSArray<NSValue *> *sizes = @[
        [NSValue valueWithCGSize:CGSizeMake(694, 353)], // iPhone landscape safe area
        [NSValue valueWithCGSize:CGSizeMake(320, 568)], // narrow phone
        [NSValue valueWithCGSize:CGSizeMake(800, 200)]  // wide/short viewport
    ];
    for (NSValue *sizeValue in sizes) {
        CGSize size = sizeValue.CGSizeValue;
        UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size.width, size.height)];
        LWGMUDKeyboardView *keyboard = [LWGMUDKeyboardView keyboardWithMachine:0 frame:container.bounds];
        [container addSubview:keyboard];
        [container layoutIfNeeded];

        NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
        [self collectButtonsInView:keyboard into:buttons];
        XCTAssertEqual(buttons.count, 11);

        BOOL landscapeLike = size.width >= size.height;
        CGFloat minDirSize = CGFLOAT_MAX;
        CGFloat minRightSize = CGFLOAT_MAX;
        for (UIButton *btn in buttons) {
            CGRect frame = [keyboard convertRect:btn.bounds fromView:btn];
            XCTAssertGreaterThanOrEqual(frame.origin.x, -0.5);
            XCTAssertGreaterThanOrEqual(frame.origin.y, -0.5);
            XCTAssertLessThanOrEqual(CGRectGetMaxX(frame), size.width + 0.5);
            XCTAssertLessThanOrEqual(CGRectGetMaxY(frame), size.height + 0.5);
            if (landscapeLike) {
                XCTAssertEqualWithAccuracy(frame.size.width / MAX(frame.size.height, 1.0), 1.0, 0.12,
                                           @"round key %@ distorted on %.0fx%.0f: %.1fx%.1f",
                                           [btn titleForState:UIControlStateNormal],
                                           size.width, size.height, frame.size.width, frame.size.height);
            }
            if ([btn.accessibilityIdentifier hasPrefix:@"gmud.corner."]) continue;
            if (CGRectGetMidX(frame) < size.width / 2.0) {
                minDirSize = MIN(minDirSize, MIN(frame.size.width, frame.size.height));
            } else {
                minRightSize = MIN(minRightSize, MIN(frame.size.width, frame.size.height));
            }
        }
        if (size.width >= 640 && size.height >= 300) {
            XCTAssertGreaterThanOrEqual(minDirSize, 68.0, @"D-pad keys too small: %.1f", minDirSize);
            XCTAssertLessThanOrEqual(minDirSize, 78.0, @"D-pad keys too large: %.1f", minDirSize);
            XCTAssertGreaterThanOrEqual(minRightSize, 75.0, @"right-panel keys too small: %.1f", minRightSize);
            XCTAssertLessThanOrEqual(minRightSize, 85.0, @"right-panel keys too large: %.1f", minRightSize);
        }
    }
}

- (void)toggleLCDZoomBarInView:(LWWQXGMUDScreenView *)screen {
    UITapGestureRecognizer *doubleTap = nil;
    for (UIGestureRecognizer *gesture in screen.gestureRecognizers) {
        if ([gesture isKindOfClass:[UITapGestureRecognizer class]] &&
            ((UITapGestureRecognizer *)gesture).numberOfTapsRequired == 2) {
            doubleTap = (UITapGestureRecognizer *)gesture;
            break;
        }
    }
    XCTAssertNotNil(doubleTap, @"missing double-tap gesture");
    [screen performSelector:NSSelectorFromString(@"handleLCDDoubleTap:") withObject:doubleTap];
}

/// The +/- controls must resize the GMUD LCD while keeping its pixel aspect,
/// centring it, clamping at 50%-100%, and persisting the chosen scale.
- (void)testGMUDLCDScaleButtonsResizeLCDWithoutDistortion {
    LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:CGRectZero
                                                                      style:LWScreenStyleLandscape
                                                                    machine:0
                                                                   delegate:[[LWGMUDTestDelegate alloc] init]];
    [self.window addSubview:screen];
    [screen lw_makeConstraints:^(LWConstraintMaker *make) {
        make.edges.equalTo(self.window);
    }];
    [self.window layoutIfNeeded];

    [self toggleLCDZoomBarInView:screen];
    UIButton *zoomOut = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.lcd.zoomOut" inView:screen];
    UIButton *zoomIn = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.lcd.zoomIn" inView:screen];
    UILabel *label = (UILabel *)[self viewWithAccessibilityIdentifier:@"gmud.lcd.scaleLabel" inView:screen];
    XCTAssertNotNil(zoomOut);
    XCTAssertNotNil(zoomIn);
    XCTAssertNotNil(label);
    XCTAssertFalse([self hasAmbiguousLayoutInView:screen]);
    XCTAssertEqualObjects(label.text, @"100%");
    XCTAssertTrue(zoomOut.enabled);
    XCTAssertFalse(zoomIn.enabled);

    CGFloat fullWidth = screen.lcdView.bounds.size.width;
    XCTAssertGreaterThan(fullWidth, 0.0);
    CGFloat aspect = screen.lcdView.bounds.size.height / fullWidth;
    XCTAssertEqualWithAccuracy(aspect, 0.5, 0.01);

    for (NSInteger i = 0; i < 5; ++i) {
        [zoomOut sendActionsForControlEvents:UIControlEventTouchUpInside];
        [self.window layoutIfNeeded];
    }
    XCTAssertEqualWithAccuracy(screen.lcdView.bounds.size.width, fullWidth * 0.5, 1.0);
    XCTAssertEqualWithAccuracy(screen.lcdView.bounds.size.height / screen.lcdView.bounds.size.width,
                               aspect, 0.01);
    XCTAssertEqualObjects(label.text, @"50%");
    XCTAssertFalse(zoomOut.enabled);
    XCTAssertTrue(zoomIn.enabled);
    XCTAssertEqualWithAccuracy([[LWDisplaySettings sharedManager] gmudLCDScale], 0.5, 0.001);
    CGPoint lcdCenter = [screen convertPoint:screen.lcdView.center fromView:screen.lcdView.superview];
    XCTAssertEqualWithAccuracy(lcdCenter.x, CGRectGetWidth(screen.bounds) / 2.0, 1.0);
    XCTAssertEqualWithAccuracy(lcdCenter.y,
                               ([screen lcdTopSafeInset] + CGRectGetHeight(screen.bounds) - 4.0) / 2.0,
                               1.0);
    UIView *scaleBar = [self viewWithAccessibilityIdentifier:@"gmud.lcd.scaleBar" inView:screen];
    XCTAssertNotNil(scaleBar);
    XCTAssertFalse(scaleBar.hidden);

    // At the lower bound extra taps must not shrink further.
    [zoomOut sendActionsForControlEvents:UIControlEventTouchUpInside];
    [self.window layoutIfNeeded];
    XCTAssertEqualWithAccuracy(screen.lcdView.bounds.size.width, fullWidth * 0.5, 1.0);

    for (NSInteger i = 0; i < 5; ++i) {
        [zoomIn sendActionsForControlEvents:UIControlEventTouchUpInside];
        [self.window layoutIfNeeded];
    }
    XCTAssertEqualWithAccuracy(screen.lcdView.bounds.size.width, fullWidth, 1.0);
    XCTAssertEqualObjects(label.text, @"100%");
    XCTAssertTrue(zoomOut.enabled);
    XCTAssertFalse(zoomIn.enabled);
    XCTAssertEqualWithAccuracy([[LWDisplaySettings sharedManager] gmudLCDScale], 1.0, 0.001);
}

/// 电源 - 存/读 sit side by side in the top-left corner and 切换 in the
/// top-right, clear of the D-pad/right panel and the top-centre LCD zoom
/// controls, and forward the expected machine-specific key codes.
- (void)testGMUDCornerButtonsPositionedTopLeftAndTopRight {
    for (NSNumber *machine in @[@(0), @(1), @(2)]) {
        CGSize size = CGSizeMake(694, 353);
        NSInteger expectedPowerCode = (machine.integerValue == LWWQXMachineTypeNC3000)
            ? kWQXNC3000KeyPower
            : (machine.integerValue == LWWQXMachineTypeBK4980 ? 0x00 : 0x0F);
        LWGMUDTestDelegate *delegate = [[LWGMUDTestDelegate alloc] init];
        UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size.width, size.height)];
        [self.window addSubview:container];
        LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:container.bounds
                                                                          style:LWScreenStyleLandscape
                                                                        machine:machine.integerValue
                                                                       delegate:delegate];
        [container addSubview:screen];
        [self.window layoutIfNeeded];

        UIButton *power = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.corner.power" inView:screen];
        UIButton *save = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.corner.save" inView:screen];
        UIButton *toggle = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.corner.switch" inView:screen];
        XCTAssertNotNil(power);
        XCTAssertNotNil(save);
        XCTAssertNotNil(toggle);
        XCTAssertEqualObjects([power titleForState:UIControlStateNormal], @"电源");
        XCTAssertEqualObjects([save titleForState:UIControlStateNormal], @"存/读");
        XCTAssertEqualObjects([toggle titleForState:UIControlStateNormal], @"切换");
        XCTAssertEqual(power.tag, expectedPowerCode);
        XCTAssertEqual(save.tag, kWQXCustomKeyCodeSave);
        XCTAssertEqual(toggle.tag, kWQXCustomKeyCodeSwitch);

        CGRect powerFrame = [screen convertRect:power.bounds fromView:power];
        CGRect saveFrame = [screen convertRect:save.bounds fromView:save];
        CGRect toggleFrame = [screen convertRect:toggle.bounds fromView:toggle];
        XCTAssertGreaterThanOrEqual(powerFrame.size.width, 44.0);
        XCTAssertGreaterThanOrEqual(saveFrame.size.width, 44.0);
        XCTAssertEqualWithAccuracy(powerFrame.size.width / powerFrame.size.height, 1.0, 0.05);
        XCTAssertEqualWithAccuracy(saveFrame.size.width / saveFrame.size.height, 1.0, 0.05);
        XCTAssertEqualWithAccuracy(toggleFrame.size.width / toggleFrame.size.height, 1.0, 0.05);
        XCTAssertEqualWithAccuracy(powerFrame.size.width, saveFrame.size.width, 0.5);
        XCTAssertLessThan(CGRectGetMidX(powerFrame), size.width * 0.25);
        XCTAssertLessThan(CGRectGetMidX(saveFrame), size.width * 0.25);
        XCTAssertGreaterThan(CGRectGetMidX(toggleFrame), size.width * 0.75);
        XCTAssertLessThan(CGRectGetMidY(powerFrame), size.height * 0.25);
        XCTAssertLessThan(CGRectGetMidY(saveFrame), size.height * 0.25);
        XCTAssertLessThan(CGRectGetMidY(toggleFrame), size.height * 0.25);
        XCTAssertEqualWithAccuracy(CGRectGetMidY(powerFrame), CGRectGetMidY(saveFrame), 1.0);
        XCTAssertEqualWithAccuracy(CGRectGetMidY(saveFrame), CGRectGetMidY(toggleFrame), 1.0);
        XCTAssertEqualWithAccuracy(CGRectGetMinX(saveFrame) - CGRectGetMaxX(powerFrame), 8.0, 0.5,
                                   @"电源 must sit immediately to the left of 存/读");
        UIView *scaleBar = [self viewWithAccessibilityIdentifier:@"gmud.lcd.scaleBar" inView:screen];
        XCTAssertEqual(CGRectIntersectsRect(scaleBar.frame, powerFrame), NO,
                       @"zoom bar must not overlap 电源");
        XCTAssertEqual(CGRectIntersectsRect(scaleBar.frame, saveFrame), NO,
                       @"zoom bar must not overlap 存/读");
        XCTAssertEqual(CGRectIntersectsRect(scaleBar.frame, toggleFrame), NO,
                       @"zoom bar must not overlap 切换");

        NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
        [self collectButtonsInView:screen into:buttons];
        for (UIButton *other in buttons) {
            if (other == power || other == save || other == toggle) continue;
            CGRect otherFrame = [screen convertRect:other.bounds fromView:other];
            XCTAssertEqual(CGRectIntersectsRect(powerFrame, otherFrame), NO,
                           @"电源 overlaps %@", [other titleForState:UIControlStateNormal]);
            XCTAssertEqual(CGRectIntersectsRect(saveFrame, otherFrame), NO,
                           @"存/读 overlaps %@", [other titleForState:UIControlStateNormal]);
            XCTAssertEqual(CGRectIntersectsRect(toggleFrame, otherFrame), NO,
                           @"切换 overlaps %@", [other titleForState:UIControlStateNormal]);
        }

        [power sendActionsForControlEvents:UIControlEventTouchDown];
        [power sendActionsForControlEvents:UIControlEventTouchUpInside];
        [save sendActionsForControlEvents:UIControlEventTouchDown];
        [save sendActionsForControlEvents:UIControlEventTouchUpInside];
        [toggle sendActionsForControlEvents:UIControlEventTouchDown];
        [toggle sendActionsForControlEvents:UIControlEventTouchUpInside];
        NSArray<NSNumber *> *expected = @[@(expectedPowerCode), @(kWQXCustomKeyCodeSave),
                                          @(kWQXCustomKeyCodeSwitch)];
        XCTAssertEqualObjects(delegate.downCodes, expected);
        XCTAssertEqualObjects(delegate.upCodes, expected);
    }
}

/// Wide/short viewports must still keep the corner buttons clear of the
/// D-pad/right panel by shrinking both the corner zone and the panels, with
/// the zoom bar hidden by default.
- (void)testGMUDCornerButtonsClearPanelsOnWideShortViewports {
    NSArray<NSValue *> *sizes = @[
        [NSValue valueWithCGSize:CGSizeMake(800, 300)],
        [NSValue valueWithCGSize:CGSizeMake(800, 200)]
    ];
    for (NSValue *sizeValue in sizes) {
        CGSize size = sizeValue.CGSizeValue;
        UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size.width, size.height)];
        [self.window addSubview:container];
        LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:container.bounds
                                                                          style:LWScreenStyleLandscape
                                                                        machine:0
                                                                       delegate:[[LWGMUDTestDelegate alloc] init]];
        [container addSubview:screen];
        [self.window layoutIfNeeded];

        UIButton *power = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.corner.power" inView:screen];
        UIButton *save = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.corner.save" inView:screen];
        UIButton *toggle = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.corner.switch" inView:screen];
        CGRect powerFrame = [screen convertRect:power.bounds fromView:power];
        CGRect saveFrame = [screen convertRect:save.bounds fromView:save];
        CGRect toggleFrame = [screen convertRect:toggle.bounds fromView:toggle];
        XCTAssertGreaterThan(powerFrame.size.width, 0.0);
        XCTAssertGreaterThan(saveFrame.size.width, 0.0);
        XCTAssertGreaterThan(toggleFrame.size.width, 0.0);
        XCTAssertLessThanOrEqual(CGRectGetMaxX(saveFrame), size.width);

        UIView *scaleBar = [self viewWithAccessibilityIdentifier:@"gmud.lcd.scaleBar" inView:screen];
        XCTAssertNotNil(scaleBar);
        XCTAssertTrue(scaleBar.hidden, @"zoom bar must be hidden by default");

        NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
        [self collectButtonsInView:screen into:buttons];
        for (UIButton *other in buttons) {
            if (other == power || other == save || other == toggle) continue;
            CGRect otherFrame = [screen convertRect:other.bounds fromView:other];
            XCTAssertEqual(CGRectIntersectsRect(powerFrame, otherFrame), NO,
                           @"%.0fx%.0f: 电源 overlaps %@", size.width, size.height,
                           [other titleForState:UIControlStateNormal]);
            XCTAssertEqual(CGRectIntersectsRect(saveFrame, otherFrame), NO,
                           @"%.0fx%.0f: 存/读 overlaps %@", size.width, size.height,
                           [other titleForState:UIControlStateNormal]);
            XCTAssertEqual(CGRectIntersectsRect(toggleFrame, otherFrame), NO,
                           @"%.0fx%.0f: 切换 overlaps %@", size.width, size.height,
                           [other titleForState:UIControlStateNormal]);
        }
    }
}

/// On narrower-than-designed viewports, the three corner buttons must give up
/// their 44pt tap-target floor rather than overlap each other.
- (void)testGMUDCornerButtonsDoNotCollideOnNarrowViewports {
    for (NSValue *sizeValue in @[[NSValue valueWithCGSize:CGSizeMake(240, 400)],
                                 [NSValue valueWithCGSize:CGSizeMake(160, 400)]]) {
        CGSize size = sizeValue.CGSizeValue;
        UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size.width, size.height)];
        [self.window addSubview:container];
        LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:container.bounds
                                                                          style:LWScreenStyleLandscape
                                                                        machine:0
                                                                       delegate:[[LWGMUDTestDelegate alloc] init]];
        [container addSubview:screen];
        [self.window layoutIfNeeded];

        XCTAssertFalse([self hasAmbiguousLayoutInView:screen]);
        UIButton *power = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.corner.power" inView:screen];
        UIButton *save = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.corner.save" inView:screen];
        UIButton *toggle = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.corner.switch" inView:screen];
        CGRect powerFrame = [screen convertRect:power.bounds fromView:power];
        CGRect saveFrame = [screen convertRect:save.bounds fromView:save];
        CGRect toggleFrame = [screen convertRect:toggle.bounds fromView:toggle];
        XCTAssertGreaterThan(powerFrame.size.width, 0.0);
        XCTAssertGreaterThan(saveFrame.size.width, 0.0);
        XCTAssertGreaterThan(toggleFrame.size.width, 0.0);
        XCTAssertGreaterThanOrEqual(CGRectGetMinX(powerFrame), -0.5);
        XCTAssertLessThanOrEqual(CGRectGetMaxX(toggleFrame), size.width + 0.5);
        XCTAssertGreaterThanOrEqual(CGRectGetMinX(saveFrame) - CGRectGetMaxX(powerFrame), 7.5,
                                    @"%.0fx%.0f: 电源 must stay left of 存/读", size.width, size.height);
        XCTAssertGreaterThanOrEqual(CGRectGetMinX(toggleFrame) - CGRectGetMaxX(saveFrame), 7.5,
                                    @"%.0fx%.0f: 存/读 must stay left of 切换", size.width, size.height);
    }
}

/// At 100% the game LCD must fit fully inside the viewport (never clip on
/// BBK4980's 159x96 screen or wide/short viewports); surplus becomes margins.
- (void)testGMUDLCDFitAtFullScaleNeverClips {
    NSArray<NSNumber *> *machines = @[@(0), @(2)];
    NSArray<NSValue *> *sizes = @[
        [NSValue valueWithCGSize:CGSizeMake(694, 353)],
        [NSValue valueWithCGSize:CGSizeMake(800, 200)]
    ];
    for (NSNumber *machine in machines) {
        for (NSValue *sizeValue in sizes) {
            CGSize size = sizeValue.CGSizeValue;
            UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size.width, size.height)];
            [self.window addSubview:container];
            LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:container.bounds
                                                                              style:LWScreenStyleLandscape
                                                                            machine:machine.integerValue
                                                                           delegate:[[LWGMUDTestDelegate alloc] init]];
            [container addSubview:screen];
            [self.window layoutIfNeeded];

            CGRect lcdFrame = screen.lcdView.frame;
            XCTAssertGreaterThanOrEqual(lcdFrame.origin.x, -0.5);
            XCTAssertGreaterThanOrEqual(lcdFrame.origin.y, -0.5);
            XCTAssertLessThanOrEqual(CGRectGetMaxX(lcdFrame), size.width + 0.5);
            XCTAssertLessThanOrEqual(CGRectGetMaxY(lcdFrame), size.height + 0.5);
            CGFloat expectedAspect = (machine.integerValue == 2) ? (96.0 / 159.0) : 0.5;
            XCTAssertEqualWithAccuracy(CGRectGetHeight(lcdFrame) / CGRectGetWidth(lcdFrame),
                                       expectedAspect, 0.01);
            XCTAssertEqualWithAccuracy(CGRectGetMidX(lcdFrame), size.width / 2.0, 1.0);
            XCTAssertEqualWithAccuracy(CGRectGetMidY(lcdFrame),
                                       ([screen lcdTopSafeInset] + size.height - 4.0) / 2.0, 1.0);
            UIView *scaleBar = [self viewWithAccessibilityIdentifier:@"gmud.lcd.scaleBar" inView:screen];
            XCTAssertGreaterThan(scaleBar.frame.size.width, 0.0);
            XCTAssertLessThanOrEqual(scaleBar.frame.size.width, 100.0,
                                     @"zoom bar must stay compact");
            XCTAssertLessThanOrEqual(scaleBar.frame.size.height, 26.0,
                                     @"zoom bar must stay compact");
            XCTAssertEqualWithAccuracy(CGRectGetHeight(lcdFrame),
                                       size.height - [screen lcdTopSafeInset] - 4.0, 1.0,
                                       @"100%% LCD should use the full fitted height");
            XCTAssertTrue(scaleBar.hidden, @"zoom bar must be hidden by default");
        }
    }
}

/// Changing bounds (rotation / resize) must recompute the fit baseline and
/// keep the chosen scale applied, centred, and unclipped.
- (void)testGMUDLCDScaleSurvivesBoundsChange {
    [[LWDisplaySettings sharedManager] setGmudLCDScale:0.8];
    LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:CGRectMake(0, 0, 694, 353)
                                                                      style:LWScreenStyleLandscape
                                                                    machine:2
                                                                   delegate:[[LWGMUDTestDelegate alloc] init]];
    [self.window addSubview:screen];
    [self.window layoutIfNeeded];
    // 4pt bottom fit inset; top band tracks the corner row.
    CGFloat fitWidth = (353.0 - [screen lcdTopSafeInset] - 4.0) / (96.0 / 159.0);
    XCTAssertEqualWithAccuracy(screen.lcdView.bounds.size.width, fitWidth * 0.8, 1.0);

    screen.frame = CGRectMake(0, 0, 800, 200);
    [self.window layoutIfNeeded];
    CGFloat newFitWidth = MIN(800.0, (200.0 - [screen lcdTopSafeInset] - 4.0) / (96.0 / 159.0));
    XCTAssertEqualWithAccuracy(screen.lcdView.bounds.size.width, newFitWidth * 0.8, 1.0);
    XCTAssertEqualWithAccuracy(screen.lcdView.bounds.size.height / screen.lcdView.bounds.size.width,
                               96.0 / 159.0, 0.01);
    XCTAssertLessThanOrEqual(CGRectGetMaxY(screen.lcdView.frame), 200.0);
    CGPoint lcdCenter = [screen convertPoint:screen.lcdView.center fromView:screen.lcdView.superview];
    XCTAssertEqualWithAccuracy(lcdCenter.x, 400.0, 1.0);
    XCTAssertEqualWithAccuracy(lcdCenter.y,
                               ([screen lcdTopSafeInset] + 200.0 - 4.0) / 2.0, 1.0);
}

/// Every scale step must shrink the LCD relative to the fit baseline, even
/// when that baseline is height-limited (BBK4980 159x96 on 694x353).
- (void)testGMUDLCDScaleStepsAllChangeSizeOnFitConstrainedViewport {
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 694, 353)];
    [self.window addSubview:container];
    LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:container.bounds
                                                                      style:LWScreenStyleLandscape
                                                                    machine:2
                                                                   delegate:[[LWGMUDTestDelegate alloc] init]];
    [container addSubview:screen];
    [container layoutIfNeeded];

    UIButton *zoomOut = (UIButton *)[self viewWithAccessibilityIdentifier:@"gmud.lcd.zoomOut" inView:screen];
    CGFloat baseWidth = screen.lcdView.bounds.size.width;
    XCTAssertLessThan(baseWidth, 694.0, @"BBK4980 100%% should be height-fit, not full width");

    CGFloat previousWidth = baseWidth;
    for (NSInteger step = 1; step <= 5; ++step) {
        [zoomOut sendActionsForControlEvents:UIControlEventTouchUpInside];
        [container layoutIfNeeded];
        CGFloat width = screen.lcdView.bounds.size.width;
        XCTAssertLessThan(width, previousWidth - 1.0,
                          @"step %ld did not shrink the LCD (%.1f -> %.1f)",
                          (long)step, previousWidth, width);
        XCTAssertEqualWithAccuracy(screen.lcdView.bounds.size.height / width, 96.0 / 159.0, 0.01);
        XCTAssertLessThanOrEqual(CGRectGetMaxY(screen.lcdView.frame), 353.0);
        previousWidth = width;
    }
    XCTAssertEqualWithAccuracy(previousWidth, baseWidth * 0.5, 1.0);
}

/// The zoom bar is hidden by default and toggled by a double-tap gesture;
/// disabling double-tap in settings hides it and disables the gesture.
- (void)testGMUDLCDZoomBarDoubleTapToggle {
    LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:self.window.bounds
                                                                      style:LWScreenStyleLandscape
                                                                    machine:0
                                                                   delegate:[[LWGMUDTestDelegate alloc] init]];
    [self.window addSubview:screen];
    [self.window layoutIfNeeded];

    UIView *scaleBar = [self viewWithAccessibilityIdentifier:@"gmud.lcd.scaleBar" inView:screen];
    XCTAssertNotNil(scaleBar);
    XCTAssertTrue(scaleBar.hidden);
    UITapGestureRecognizer *doubleTap = nil;
    for (UIGestureRecognizer *gesture in screen.gestureRecognizers) {
        if ([gesture isKindOfClass:[UITapGestureRecognizer class]] &&
            ((UITapGestureRecognizer *)gesture).numberOfTapsRequired == 2) {
            doubleTap = (UITapGestureRecognizer *)gesture;
            break;
        }
    }
    XCTAssertNotNil(doubleTap);
    XCTAssertTrue(doubleTap.enabled);

    [self toggleLCDZoomBarInView:screen];
    XCTAssertFalse(scaleBar.hidden);
    [self toggleLCDZoomBarInView:screen];
    XCTAssertTrue(scaleBar.hidden);

    [[LWDisplaySettings sharedManager] setGmudLCDDoubleTapEnabled:NO];
    XCTAssertFalse(doubleTap.enabled);
    XCTAssertTrue(scaleBar.hidden);
    [[LWDisplaySettings sharedManager] setGmudLCDDoubleTapEnabled:YES];
    XCTAssertTrue(doubleTap.enabled);
}

/// Settings entry exposes the double-tap switch and the default LCD scale.
- (void)testGMUDDisplayOptionsSettingsAndSettingsEntry {
    [[LWDisplaySettings sharedManager] setGmudLCDScale:0.8];
    LWWQXGMUDScreenView *screen = [[LWWQXGMUDScreenView alloc] initWithFrame:self.window.bounds
                                                                      style:LWScreenStyleLandscape
                                                                    machine:0
                                                                   delegate:[[LWGMUDTestDelegate alloc] init]];
    [self.window addSubview:screen];
    [self.window layoutIfNeeded];
    CGFloat fullWidth = screen.lcdView.bounds.size.width / 0.8; // 100% baseline

    LWAboutViewController *settings = [[LWAboutViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
    self.window.rootViewController = nav;
    [self.window layoutIfNeeded];

    UITableView *settingsTable = (UITableView *)[self viewWithAccessibilityIdentifier:@"settings.table"
                                                                              inView:settings.view];
    XCTAssertNotNil(settingsTable);
    NSIndexPath *entry = [NSIndexPath indexPathForRow:2 inSection:0];
    UITableViewCell *entryCell = [settingsTable cellForRowAtIndexPath:entry];
    XCTAssertEqualObjects(entryCell.textLabel.text, @"游戏界面 LCD");
    XCTAssertTrue([entryCell.detailTextLabel.text containsString:@"80%"]);
    XCTAssertTrue([entryCell.detailTextLabel.text containsString:@"双击开"]);

    [(id<UITableViewDelegate>)settings tableView:settingsTable didSelectRowAtIndexPath:entry];
    LWGMUDDisplayOptionsViewController *options =
        (LWGMUDDisplayOptionsViewController *)nav.topViewController;
    XCTAssertTrue([options isKindOfClass:[LWGMUDDisplayOptionsViewController class]]);
    [options loadViewIfNeeded];
    [options.view layoutIfNeeded];

    UISwitch *toggle = (UISwitch *)[self viewWithAccessibilityIdentifier:@"gmudSettings.switch.doubleTap"
                                                                 inView:options.view];
    XCTAssertNotNil(toggle);
    XCTAssertTrue(toggle.on);
    toggle.on = NO;
    [toggle sendActionsForControlEvents:UIControlEventValueChanged];
    XCTAssertFalse([LWDisplaySettings sharedManager].gmudLCDDoubleTapEnabled);

    UITableView *optionsTable = (UITableView *)[self viewWithAccessibilityIdentifier:@"gmudSettings.table"
                                                                             inView:options.view];
    XCTAssertNotNil(optionsTable);
    [(id<UITableViewDelegate>)options tableView:optionsTable
                      didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:3 inSection:1]];
    XCTAssertEqualWithAccuracy([LWDisplaySettings sharedManager].gmudLCDScale, 0.7, 0.001);
    [self.window layoutIfNeeded];
    XCTAssertEqualWithAccuracy(screen.lcdView.bounds.size.width, fullWidth * 0.7, 1.0,
                               @"live GMUD screen must follow the default scale setting");

    [settingsTable reloadData];
    entryCell = [settingsTable cellForRowAtIndexPath:entry];
    XCTAssertTrue([entryCell.detailTextLabel.text containsString:@"70%"]);
    XCTAssertTrue([entryCell.detailTextLabel.text containsString:@"双击关"]);
}

- (void)testBK4980RootViewCanToggleGMUDLayout {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"gmud_test" directory:@"bbk4980"];
    archive.machine = 2;
    LWWQXRootViewController *vc = [[LWWQXRootViewController alloc] initWithArchive:archive];
    // Attach the view directly: no rootViewController transition, so no
    // unrelated UIKit appearance-transition noise in the test log.
    vc.view.frame = self.window.bounds;
    [self.window addSubview:vc.view];
    [vc.view layoutIfNeeded];
    XCTAssertNotNil([self viewOfClass:[LWWQXDefaultScreenView class] inView:vc.view]);
    XCTAssertNil([self viewOfClass:[LWWQXGMUDScreenView class] inView:vc.view]);

    // Force a stale _appliedScreenStyle: switchScreenLayout must resync it to
    // the style of the newly created screenView, otherwise viewDidLayoutSubviews
    // redundantly calls setStyle: and rebuilds constraints on the next layout.
    NSInteger actualStyle = [[vc valueForKey:@"_appliedScreenStyle"] integerValue];
    NSInteger staleStyle = (actualStyle == LWScreenStylePortrait)
        ? LWScreenStyleLandscape : LWScreenStylePortrait;
    [vc setValue:@(staleStyle) forKey:@"_appliedScreenStyle"];

    // Exercise the real 切换 custom key path from the delegate protocol.
    id<LWKeyboardViewDelegate> keyboardTarget = (id<LWKeyboardViewDelegate>)vc;
    [keyboardTarget keyboardView:nil didKeyup:kWQXCustomKeyCodeSwitch];
    [self.window layoutIfNeeded];
    LWWQXGMUDScreenView *gmud = (LWWQXGMUDScreenView *)[self viewOfClass:[LWWQXGMUDScreenView class] inView:vc.view];
    XCTAssertNotNil(gmud);
    XCTAssertEqual(gmud.machine, 2);
    XCTAssertFalse([self hasAmbiguousLayoutInView:gmud]);
    XCTAssertEqual([[vc valueForKey:@"_appliedScreenStyle"] integerValue], actualStyle);

    [keyboardTarget keyboardView:nil didKeyup:kWQXCustomKeyCodeSwitch];
    [self.window layoutIfNeeded];
    XCTAssertNil([self viewOfClass:[LWWQXGMUDScreenView class] inView:vc.view]);
    XCTAssertNotNil([self viewOfClass:[LWWQXDefaultScreenView class] inView:vc.view]);
    XCTAssertEqual([[vc valueForKey:@"_appliedScreenStyle"] integerValue], actualStyle);
}

@end

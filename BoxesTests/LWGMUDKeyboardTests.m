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
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    [self.window makeKeyAndVisible];
}

- (void)tearDown {
    [LWEmulationRunner stopAllActiveRunners];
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
        @(kWQXCustomKeyCodeSave), @(kWQXCustomKeyCodeSwitch)
    ];
    NSSet<NSNumber *> *expected = [NSSet setWithArray:expectedCodes];
    XCTAssertEqualObjects(tags, expected);
    XCTAssertEqual(tags.count, 8);
    XCTAssertFalse([tags containsObject:@(0)], @"no empty placeholder buttons");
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
            return [view convertPoint:b.center fromView:b.superview].x > midX;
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
    NSArray<NSNumber *> *expectedCodes = @[
        @(0x1A), @(0x1B), @(0x3F), @(0x1F),
        @(0x1D), @(0x3B), @(0x13), @(0x10),
        @(kWQXCustomKeyCodeSave), @(kWQXCustomKeyCodeSwitch)
    ];
    NSSet<NSNumber *> *expected = [NSSet setWithArray:expectedCodes];
    LWGMUDKeyboardView *nc1020 = [LWGMUDKeyboardView keyboardWithMachine:0 frame:CGRectZero];
    LWGMUDKeyboardView *nc3000 = [LWGMUDKeyboardView keyboardWithMachine:1 frame:CGRectZero];
    XCTAssertEqualObjects([NSSet setWithArray:[self buttonTagsInView:nc1020]], expected);
    XCTAssertEqualObjects([NSSet setWithArray:[self buttonTagsInView:nc3000]], expected);

    // Labels and visual order must align too: (返回/飞行/切换) above (确定/菜单/保存).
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
        [NSString stringWithFormat:@"切换@%zd", (NSInteger)kWQXCustomKeyCodeSwitch],
        [NSString stringWithFormat:@"确定@%zd", (NSInteger)0x1D],
        [NSString stringWithFormat:@"菜单@%zd", (NSInteger)0x13],
        [NSString stringWithFormat:@"保存@%zd", (NSInteger)kWQXCustomKeyCodeSave]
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

    // Round gmud_arrow_btn_* backgrounds must not stretch into ovals.
    for (NSNumber *tag in @[@(0x2F), @(0x2E), @(kWQXCustomKeyCodeSave), @(kWQXCustomKeyCodeSwitch)]) {
        UIButton *btn = [self buttonWithTag:tag.integerValue inView:screen];
        XCTAssertNotNil(btn, @"missing 4980 GMUD button %@", tag);
        CGFloat w = btn.bounds.size.width;
        CGFloat h = btn.bounds.size.height;
        XCTAssertGreaterThan(w, 0);
        XCTAssertEqualWithAccuracy(w, h, 1.0, @"4980 GMUD button %@ should be square, got %.1fx%.1f", tag, w, h);
    }

    // 2x2 display order: (返回, 切换) above (确定, 保存).
    CGPoint (^centerInScreen)(NSInteger) = ^CGPoint(NSInteger tag) {
        UIButton *b = [self buttonWithTag:tag inView:screen];
        return [screen convertPoint:b.center fromView:b.superview];
    };
    CGPoint back = centerInScreen(0x2E);
    CGPoint toggle = centerInScreen(kWQXCustomKeyCodeSwitch);
    CGPoint enter = centerInScreen(0x2F);
    CGPoint save = centerInScreen(kWQXCustomKeyCodeSave);
    XCTAssertLessThan(back.y, enter.y);
    XCTAssertLessThan(toggle.y, save.y);
    XCTAssertLessThan(back.x, toggle.x);
    XCTAssertLessThan(enter.x, save.x);

    // 4980 direction keys must forward verbatim — no NC1020 0x30 (digit 9) injection.
    [screen keyboardView:nil didKeydown:0x35];
    [screen keyboardView:nil didKeyup:0x35];
    XCTAssertEqualObjects(delegate.downCodes, @[@(0x35)]);
    XCTAssertEqualObjects(delegate.upCodes, @[@(0x35)]);

    // NC1020 still gets the 0x30 speed-up key alongside its direction key.
    LWGMUDTestDelegate *nc1020Delegate = [[LWGMUDTestDelegate alloc] init];
    LWWQXGMUDScreenView *nc1020Screen = [[LWWQXGMUDScreenView alloc] initWithFrame:CGRectZero
                                                                             style:LWScreenStylePortrait
                                                                           machine:0
                                                                          delegate:nc1020Delegate];
    [nc1020Screen keyboardView:nil didKeydown:0x1A];
    XCTAssertEqualObjects(nc1020Delegate.downCodes, (@[@(0x30), @(0x1A)]));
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

    // Exercise the real 切换 custom key path from the delegate protocol.
    id<LWKeyboardViewDelegate> keyboardTarget = (id<LWKeyboardViewDelegate>)vc;
    [keyboardTarget keyboardView:nil didKeyup:kWQXCustomKeyCodeSwitch];
    [self.window layoutIfNeeded];
    LWWQXGMUDScreenView *gmud = (LWWQXGMUDScreenView *)[self viewOfClass:[LWWQXGMUDScreenView class] inView:vc.view];
    XCTAssertNotNil(gmud);
    XCTAssertEqual(gmud.machine, 2);
    XCTAssertFalse([self hasAmbiguousLayoutInView:gmud]);

    [keyboardTarget keyboardView:nil didKeyup:kWQXCustomKeyCodeSwitch];
    [self.window layoutIfNeeded];
    XCTAssertNil([self viewOfClass:[LWWQXGMUDScreenView class] inView:vc.view]);
    XCTAssertNotNil([self viewOfClass:[LWWQXDefaultScreenView class] inView:vc.view]);
}

@end

//
//  LWRealMachineDisplayViewController.mm
//  NC1020
//

#import "LWRealMachineDisplayViewController.h"
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWWQXMachineBackend.h"
#import "LWWQXStateSlotsViewController.h"
#import "LWWQXLCDView.h"
#import "LWAudioOutput.h"
#import "LWRealMachineKeyPositions.h"
#import "LWKeyItem.h"
#import "LWAutolayout.h"
#import "UIButton+LW.h"
#import "UIColor+LW.h"
#import "MBProgressHUD+LW.h"
#import "LWEmulationRunner.h"
#import "LWHardwareInputController.h"

// Pixel coordinates below refer to pics/NC1020.png, pics/NC3000.png and
// pics/BBK4980.png (all 1086 x 1448).  The whole photo is scaled to fit the
// screen and every overlay is placed by the same scale, so the layout works
// on any device.
static const CGFloat kRealMachineImageWidth = 1086.0;
static const CGFloat kRealMachineImageHeight = 1448.0;

// Highlight tint follows light/dark mode with the same palette as the on-screen
// keyboard (UIButton+LW), so the two input surfaces stay visually consistent.
static UIColor *LWRealKeyHighlightColor(void) {
    static UIColor *color;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        color = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traitCollection) {
            NSUInteger rgb = (traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark)
                ? 0xFFC233 : 0xFFA800;
            return [[UIColor colorWithRGB:rgb] colorWithAlphaComponent:0.55];
        }];
    });
    return color;
}

// The machine keys are transparent hot zones laid over the photo, so a tap
// gives no visual feedback on its own.  A category cannot override
// -setHighlighted:, hence this small subclass that reveals a translucent pill
// while pressed — the same affordance the on-screen keyboard already uses.
@interface LWRealKeyButton : UIButton
@end

@implementation LWRealKeyButton

- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.cornerRadius = MIN(CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds)) * 0.22;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.backgroundColor = highlighted ? LWRealKeyHighlightColor() : [UIColor clearColor];
}

@end

@interface LWRealMachineDisplayViewController () <LWHardwareInputControllerDelegate>
{
    BOOL _stoppedForPowerOff;
    BOOL _didPopForShutdown;
    CGRect _lcdPixelRect;
    // Layout orientation of the toolbar; -1 = not laid out yet.  Only remake
    // constraints when it actually flips to avoid work every layout pass.
    NSInteger _toolbarLandscape;
}
@property (nonatomic, strong) LWWQXArchive *archive;
@property (nonatomic, strong) LWWQXMachineBackend *backend;
@property (nonatomic, strong) LWEmulationRunner *emulationRunner;
@property (nonatomic, strong) LWHardwareInputController *hardwareInput;
@property (nonatomic, strong) LWAudioOutput *audioOutput;
@property (nonatomic, strong) UIView *machineView;
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) LWWQXLCDView *lcdView;
@property (nonatomic, strong) NSMutableArray<NSValue *> *keySpecs;
@property (nonatomic, strong) NSMutableArray<UIButton *> *keyButtons;
@property (nonatomic, copy, nullable) NSString *startupWarningMessage;
// Translucent strip above the photo for emulator-only actions (the photo
// itself only contains real machine keys).
@property (nonatomic, strong) UIView *toolbar;
@property (nonatomic, strong) UIStackView *toolbarStack;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, UIButton *> *toolbarButtons;
@end

@implementation LWRealMachineDisplayViewController

- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    return [self initWithArchive:archive backend:nil];
}

- (instancetype)initWithArchive:(LWWQXArchive *)archive
                        backend:(nullable LWWQXMachineBackend *)backend {
    if (self = [super initWithNibName:nil bundle:nil]) {
        self.archive = archive;
        self.backend = backend;
        self.keySpecs = [NSMutableArray array];
        self.keyButtons = [NSMutableArray array];
        self.toolbarButtons = [NSMutableDictionary dictionary];
        _toolbarLandscape = -1;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Nav-bar visibility is handled in viewWillAppear so it can ride the push
    // transition; setting it here (before the transition starts) makes it snap.
    self.view.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1.0];

    // Stop any runner from a simulator page left on the nav stack before this
    // page resets/reloads the process-global emulator core.
    [LWEmulationRunner stopAllActiveRunners];

    if (!self.backend) {
        self.backend = [LWWQXMachineBackend machineWithArchive:self.archive];
    }
    [self.backend initializeCore];
    if (!self.backend.coreInitialized) {
        self.startupWarningMessage = self.archive.machine == LWWQXMachineTypeBK4980
            ? @"4980 固件初始化失败，请检查 8.BIN / E.BIN 是否完整（各 2 MiB）"
            : @"固件初始化失败，请检查 ROM 文件是否完整";
    } else if (self.archive.machine == LWWQXMachineTypeBK4980 &&
               [self.archive hasGamFile] && !self.backend.hasActiveGam) {
        self.startupWarningMessage = @"游戏资料 .gam 加载失败，已按学习机启动";
    }

    __weak typeof(self) weakSelf = self;
    self.emulationRunner = [[LWEmulationRunner alloc] initWithBackend:self.backend redrawBlock:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf.lcdView setNeedsDisplay];
    }];

    [self setupMachineUI];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleResume:)
                                                 name:LWEmulatorResumeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleSuspend:)
                                                 name:LWEmulatorSuspendNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleBackendShutdown:)
                                                 name:LWWQXBackendDidRequestShutdownNotification
                                               object:nil];

    [self startEmulation];

    self.hardwareInput = [[LWHardwareInputController alloc] initWithMachine:self.archive.machine];
    self.hardwareInput.delegate = self;
    [self.hardwareInput start];
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
    if (self.startupWarningMessage.length) {
        NSString *message = self.startupWarningMessage;
        self.startupWarningMessage = nil;
        [MBProgressHUD lw_showMessageThenHide:message toView:self.view];
    }
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if ([self.hardwareInput handlePressesBegan:presses]) return;
    [super pressesBegan:presses withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if ([self.hardwareInput handlePressesEnded:presses]) return;
    [super pressesEnded:presses withEvent:event];
}

- (void)hardwareInputController:(LWHardwareInputController *)controller didKeyDown:(NSInteger)keyCode {
    [self handleEmulatedKeyDown:keyCode];
}

- (void)hardwareInputController:(LWHardwareInputController *)controller didKeyUp:(NSInteger)keyCode {
    [self handleEmulatedKeyUp:keyCode];
}

- (BOOL)prefersStatusBarHidden {
    // Full-screen emulator view; matches LWWQXRootViewController.
    return YES;
}

- (void)dealloc {
    [self.hardwareInput stop];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - Photo + touch overlay

- (void)setupMachineUI {
    LWWQXMachineType machine = self.archive.machine;
    NSString *imageName;
    CGRect lcdRect;
    const LWRealKeySpec *specs;
    NSInteger count;
    if (machine == LWWQXMachineTypeBK4980) {
        imageName = @"BBK4980";
        lcdRect = kLWRealLCDRectBBK4980;
        specs = kLWRealKeysBBK4980;
        count = kLWRealKeyCountBBK4980;
    } else if (machine == LWWQXMachineTypeNC3000) {
        imageName = @"NC3000";
        lcdRect = kLWRealLCDRectNC3000;
        specs = kLWRealKeysNC3000;
        count = kLWRealKeyCountNC3000;
    } else {
        imageName = @"NC1020";
        lcdRect = kLWRealLCDRectNC1020;
        specs = kLWRealKeysNC1020;
        count = kLWRealKeyCountNC1020;
    }
    UIImage *image = [UIImage imageNamed:imageName];

    self.machineView = [[UIView alloc] initWithFrame:CGRectZero];
    self.machineView.backgroundColor = [UIColor clearColor];
    [self.view addSubview:self.machineView];

    self.imageView = [[UIImageView alloc] initWithImage:image];
    self.imageView.contentMode = UIViewContentModeScaleAspectFit;
    self.imageView.userInteractionEnabled = NO;
    [self.machineView addSubview:self.imageView];

    // LCD and every touch target come from the per-machine coordinate table.
    _lcdPixelRect = lcdRect;
    self.lcdView = [[LWWQXLCDView alloc] initWithFrame:CGRectZero];
    self.lcdView.userInteractionEnabled = NO;
    [self.machineView addSubview:self.lcdView];

    for (NSInteger i = 0; i < count; ++i) {
        [self addKey:specs[i].x y:specs[i].y w:specs[i].w h:specs[i].h code:specs[i].keyCode];
    }

    [self setupToolbar];
}

- (void)setupToolbar {
    self.toolbar = [[UIView alloc] initWithFrame:CGRectZero];
    self.toolbar.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.72];
    self.toolbar.layer.cornerRadius = 10.0;
    self.toolbar.clipsToBounds = YES;
    self.toolbar.accessibilityIdentifier = @"realMachine.toolbar";
    [self.view addSubview:self.toolbar];

    NSArray<LWKeyItem *> *items = @[
        [[LWKeyItem alloc] initWithTitle:@"保存" andKeyCode:kWQXCustomKeyCodeSave andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"读档" andKeyCode:kWQXCustomKeyCodeLoad andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"加速" andKeyCode:kWQXCustomKeyCodeSeppdup andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"原速" andKeyCode:kWQXCustomKeyCodeSpeedReset andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"静音" andKeyCode:kWQXCustomKeyCodeMute andButtonStyle:kWQXKeyButtonSystem]
    ];
    UIStackView *stack = [[UIStackView alloc] initWithFrame:CGRectZero];
    // Axis + position depend on orientation and are applied in
    // updateToolbarLayoutForBounds: (landscape = left vertical strip in the
    // empty margin; portrait = horizontal strip above the photo).
    stack.distribution = UIStackViewDistributionFillEqually;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 4.0;
    stack.accessibilityIdentifier = @"realMachine.toolbarStack";
    for (LWKeyItem *item in items) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        [button setupStyle:item.buttonStyle];
        [button setTitle:item.title forState:UIControlStateNormal];
        button.tag = item.keyCode;
        button.accessibilityIdentifier = [NSString stringWithFormat:@"realMachine.toolbar.%ld",
                                          (long)item.keyCode];
        self.toolbarButtons[@(item.keyCode)] = button;
        [button addTarget:self action:@selector(toolButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [stack addArrangedSubview:button];
    }
    self.toolbarStack = stack;
    [self.toolbar addSubview:stack];
    [self applyToolbarStateTitles];

    // Install the constraints now instead of waiting for the first
    // -viewDidLayoutSubviews.  Until then the stack is frame-based with a
    // zero-width frame, so UIKit's encapsulated-layout width of 0 conflicts
    // with fillEqually + spacing and logs an unsatisfiable-constraints warning.
    [self updateToolbarLayoutForBounds:self.view.bounds];
}

/// Lay the action strip out for the current orientation.  Landscape keeps the
/// original left vertical strip (the scaled photo leaves side margins there);
/// portrait moves it to a horizontal strip above the photo so it no longer
/// covers the display area, which fills the width in portrait.
- (void)updateToolbarLayoutForBounds:(CGRect)bounds {
    // In -viewDidLoad the view bounds may still be CGRectZero; 0 >= 0 would
    // wrongly select landscape.  Treat an unset size as portrait and let
    // -viewDidLayoutSubviews correct it once the real bounds are known.
    CGFloat width = CGRectGetWidth(bounds);
    CGFloat height = CGRectGetHeight(bounds);
    BOOL landscape = width > 0.0 && height > 0.0 && width >= height;
    if (_toolbarLandscape == (landscape ? 1 : 0)) return;
    _toolbarLandscape = landscape ? 1 : 0;

    if (landscape) {
        self.toolbarStack.axis = UILayoutConstraintAxisVertical;
    } else {
        self.toolbarStack.axis = UILayoutConstraintAxisHorizontal;
    }

    [self.toolbarStack lw_remakeConstraints:^(LWConstraintMaker *make) {
        make.top.equalTo(self.toolbar).offset(4.0);
        make.left.equalTo(self.toolbar).offset(4.0);
        make.right.equalTo(self.toolbar).offset(-4.0);
        make.bottom.equalTo(self.toolbar).offset(-4.0);
    }];

    // The guide is a UILayoutGuide, not a UIView; the DSL accepts either.
    id safe = self.view.lw_safeAreaLayoutGuide ?: self.view;
    [self.toolbar lw_remakeConstraints:^(LWConstraintMaker *make) {
        if (landscape) {
            make.left.equalTo(safe).offset(8.0);
            make.centerY.equalTo(self.view);
            make.width.equalTo(@92.0);
            make.height.equalTo(@220.0);
        } else {
            make.top.equalTo(safe).offset(8.0);
            make.left.equalTo(safe).offset(8.0);
            make.right.equalTo(safe).offset(-8.0);
            make.height.equalTo(@40.0);
        }
    }];
}

- (void)applyToolbarStateTitles {
    [self.toolbarButtons[@(kWQXCustomKeyCodeMute)] setTitle:(self.archive.muted ? @"取消静音" : @"静音")
                                                   forState:UIControlStateNormal];
    [self.toolbarButtons[@(kWQXCustomKeyCodeSeppdup)] setTitle:(self.archive.speedUp ? @"加速中" : @"加速")
                                                      forState:UIControlStateNormal];
}

/// Persist a per-archive toggle.  Returns NO and leaves both the model and the
/// runtime unchanged if the config file could not be written.
- (BOOL)setSpeedUpAndPersist:(BOOL)speedUp {
    BOOL previous = self.archive.speedUp;
    self.archive.speedUp = speedUp;
    if (![[LWWQXArchiveManager sharedInstance] save]) {
        self.archive.speedUp = previous;
        [MBProgressHUD lw_showMessageThenHide:@"设置保存失败" toView:self.view];
        return NO;
    }
    [self.backend setSpeedUp:speedUp];
    return YES;
}

- (BOOL)setMutedAndPersist:(BOOL)muted {
    BOOL previous = self.archive.muted;
    self.archive.muted = muted;
    if (![[LWWQXArchiveManager sharedInstance] save]) {
        self.archive.muted = previous;
        [MBProgressHUD lw_showMessageThenHide:@"设置保存失败" toView:self.view];
        return NO;
    }
    [self.audioOutput setMuted:muted];
    return YES;
}

/// Both 存档 and 读档 open the shared multi-slot snapshot manager.
- (void)showStateSlots {
    // Do not manually stop emulation here: start/stop are paired with
    // viewDidDisappear/viewWillAppear, and stopping on iPad (where a page sheet
    // triggers neither) would leave the runner stopped after dismissing.
    LWWQXStateSlotsViewController *slotsVC =
        [[LWWQXStateSlotsViewController alloc] initWithArchive:self.archive backend:self.backend];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:slotsVC];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)handleCustomKeyAction:(NSInteger)code {
    switch (code) {
        case kWQXCustomKeyCodeSave:
        case kWQXCustomKeyCodeLoad:
            [self showStateSlots];
            break;
        case kWQXCustomKeyCodeSeppdup:
            if ([self setSpeedUpAndPersist:YES]) {
                [self applyToolbarStateTitles];
                [MBProgressHUD lw_showMessageThenHide:@"已加速" toView:self.view];
            }
            break;
        case kWQXCustomKeyCodeSpeedReset:
            if ([self setSpeedUpAndPersist:NO]) {
                [self applyToolbarStateTitles];
                [MBProgressHUD lw_showMessageThenHide:@"已恢复原速" toView:self.view];
            }
            break;
        case kWQXCustomKeyCodeMute: {
            BOOL muted = !self.archive.muted;
            if ([self setMutedAndPersist:muted]) {
                [self applyToolbarStateTitles];
                [MBProgressHUD lw_showMessageThenHide:(muted ? @"已静音" : @"声音已开启")
                                               toView:self.view];
            }
            break;
        }
        default:
            break;
    }
}

- (void)toolButtonTapped:(UIButton *)sender {
    [self handleCustomKeyAction:sender.tag];
}

- (void)addKey:(CGFloat)x y:(CGFloat)y w:(CGFloat)w h:(CGFloat)h code:(NSInteger)code {
    LWRealKeySpec spec = {x, y, w, h, code};
    [self.keySpecs addObject:[NSValue valueWithBytes:&spec objCType:@encode(LWRealKeySpec)]];

    // Use alloc/init rather than +buttonWithType: — the latter is a factory
    // that returns a UIKit private class, so our -setHighlighted: override
    // would never be called.
    LWRealKeyButton *button = [[LWRealKeyButton alloc] initWithFrame:CGRectZero];
    button.tag = code;
    [button addTarget:self action:@selector(keyDown:) forControlEvents:UIControlEventTouchDown];
    [button addTarget:self action:@selector(keyUp:) forControlEvents:UIControlEventTouchUpInside];
    [button addTarget:self action:@selector(keyUp:) forControlEvents:UIControlEventTouchUpOutside];
    [self.machineView addSubview:button];
    [self.keyButtons addObject:button];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!self.machineView) return;

    // Lay the photo out inside the safe area so it never sits under the notch
    // or Dynamic Island.  With the navigation bar hidden this is effectively
    // the full screen, but deriving from the safe area keeps it correct on
    // notched devices and if the status-bar policy changes later.
    CGRect safeFrame = self.view.safeAreaLayoutGuide.layoutFrame;
    if (CGRectIsEmpty(safeFrame)) safeFrame = self.view.bounds;
    CGFloat maxWidth = CGRectGetWidth(safeFrame) - 16.0;
    CGFloat maxHeight = CGRectGetHeight(safeFrame) - 16.0;
    CGFloat scale = MIN(maxWidth / kRealMachineImageWidth,
                        maxHeight / kRealMachineImageHeight);
    CGFloat width = kRealMachineImageWidth * scale;
    CGFloat height = kRealMachineImageHeight * scale;
    self.machineView.frame = CGRectMake(CGRectGetMidX(safeFrame) - width / 2.0,
                                        CGRectGetMidY(safeFrame) - height / 2.0,
                                        width, height);
    self.imageView.frame = self.machineView.bounds;

    CGFloat sx = scale;
    CGFloat sy = scale;
    self.lcdView.frame = CGRectMake(_lcdPixelRect.origin.x * sx,
                                    _lcdPixelRect.origin.y * sy,
                                    _lcdPixelRect.size.width * sx,
                                    _lcdPixelRect.size.height * sy);

    for (NSUInteger i = 0; i < self.keyButtons.count && i < self.keySpecs.count; ++i) {
        LWRealKeySpec spec;
        [self.keySpecs[i] getValue:&spec];
        self.keyButtons[i].frame = CGRectMake(spec.x * sx, spec.y * sy,
                                              spec.w * sx, spec.h * sy);
    }

    [self updateToolbarLayoutForBounds:self.view.bounds];
}

#pragma mark - Emulation lifecycle

- (void)startEmulation {
    if (self.emulationRunner.running) return;
    _stoppedForPowerOff = NO;
    _didPopForShutdown = NO;
    [self.lcdView setBackend:self.backend];
    [self.lcdView setNeedsDisplay];
    [self applyToolbarStateTitles];

    // NC3000 with a loaded DSP firmware produces audio; drive it just like the
    // main simulator does.
    if (self.backend.hasAudio && !self.audioOutput) {
        self.audioOutput = [[LWAudioOutput alloc] initWithBackend:self.backend muted:self.archive.muted];
        [self.audioOutput start];
    }

    [self.emulationRunner start];
}

- (void)stopEmulationWithSaveState:(BOOL)saveState {
    if (!self.emulationRunner.running) return;
    [self.emulationRunner stop];

    [self.audioOutput stop];
    self.audioOutput = nil;

    // Persist progress to the AUTO file when suspended/covered, so it never
    // overwrites the manual Save/Load snapshot.  Explicit power-off must not
    // save: the firmware has already blanked the LCD for shutdown.
    if (saveState) {
        NSError *error = nil;
        if (![self.backend saveStateAutoWithError:&error]) {
            NSLog(@"lw0717: auto save failed: %@", error);
        }
    }
}

- (void)stopEmulation {
    [self stopEmulationWithSaveState:YES];
}

- (void)handleSuspend:(NSNotification *)notification {
    if (self.emulationRunner.running) [self stopEmulation];
}

- (void)handleResume:(NSNotification *)notification {
    if (!_stoppedForPowerOff && self.view.window) [self startEmulation];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Hide the bar in step with the push animation so it doesn't snap away
    // before the transition starts; on a plain appearance apply it directly.
    // The archive list reverses this on pop.
    UINavigationController *nav = self.navigationController;
    id<UIViewControllerTransitionCoordinator> coordinator = self.transitionCoordinator;
    if (coordinator) {
        [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext>  _Nonnull context) {
            [nav setNavigationBarHidden:YES animated:NO];
        } completion:nil];
    } else {
        [nav setNavigationBarHidden:YES animated:NO];
    }
    if (!_stoppedForPowerOff) {
        [self startEmulation];
        [self.lcdView setNeedsDisplay];
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self stopEmulation];
}

#pragma mark - Keys

- (void)handleEmulatedKeyDown:(NSInteger)code {
    if (code < kWQXCustomKeyCodeBegin) {
        // Power key: snapshot the AUTO file before shutdown blanks the LCD.
        if ([LWWQXMachineBackend isPowerKeyCode:(uint8_t)code machine:self.archive.machine]) {
            NSError *error = nil;
            if (![self.backend saveStateAutoWithError:&error]) {
                NSLog(@"lw0717: power-off auto save failed: %@", error);
            }
        }
        [self.backend setKey:(uint8_t)code down:YES];
    }
}

- (void)keyDown:(UIButton *)sender {
    [self handleEmulatedKeyDown:sender.tag];
}

- (void)handleBackendShutdown:(NSNotification *)notification {
    if (notification.object != self.backend) return;
    _stoppedForPowerOff = YES;
    [self stopEmulationWithSaveState:NO];
    [self popEmulatorPageIfNeeded];
}

/// Pop this simulator page at most once; see the same helper in
/// LWWQXRootViewController.
- (void)popEmulatorPageIfNeeded {
    if (_didPopForShutdown) return;
    _didPopForShutdown = YES;
    __weak typeof(self) weakSelf = self;
    void (^popBlock)(void) = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.navigationController.topViewController == strongSelf &&
            !strongSelf.isMovingFromParentViewController) {
            [strongSelf.navigationController popViewControllerAnimated:YES];
        }
    };
    if (self.presentedViewController) {
        [self dismissViewControllerAnimated:NO completion:popBlock];
    } else {
        popBlock();
    }
}

- (void)handleEmulatedKeyUp:(NSInteger)code {
    if (code < kWQXCustomKeyCodeBegin) {
        [self.backend setKey:(uint8_t)code down:NO];
    } else {
        // F5-F8 / gamepad menu map to the app's custom actions.
        [self handleCustomKeyAction:code];
    }
    if ([LWWQXMachineBackend isPowerKeyCode:(uint8_t)code machine:self.archive.machine]) {
        if (_stoppedForPowerOff) return;
        _stoppedForPowerOff = YES;
        // Power-off: keep the last saved working screen for next launch.
        [self stopEmulationWithSaveState:NO];
        [self popEmulatorPageIfNeeded];
    }
}

- (void)keyUp:(UIButton *)sender {
    [self handleEmulatedKeyUp:sender.tag];
}

@end

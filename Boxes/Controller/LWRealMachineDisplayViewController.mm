//
//  LWRealMachineDisplayViewController.mm
//  NC1020
//

#import "LWRealMachineDisplayViewController.h"
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWWQXMachineBackend.h"
#import "LWWQXLCDView.h"
#import "LWAudioOutput.h"
#import "LWRealMachineKeyPositions.h"
#import "LWKeyItem.h"
#import "LWAutolayout.h"
#import "UIButton+LW.h"
#import "UIColor+LW.h"
#import "MBProgressHUD+LW.h"
#import <atomic>

// Pixel coordinates below refer to pics/NC1020.png and pics/NC3000.png
// (both 1086 x 1448).  The whole photo is scaled to fit the screen and every
// overlay is placed by the same scale, so the layout works on any device.
static const CGFloat kRealMachineImageWidth = 1086.0;
static const CGFloat kRealMachineImageHeight = 1448.0;
// Sentinel meaning "no simulation thread has exited yet".  Generation 0 is a
// valid thread generation, so 0 cannot be used as the initial value.
static const unsigned long long kNoThreadExited = ~0ULL;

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

@interface LWRealMachineDisplayViewController ()
{
    NSThread *_loopThread;
    // stopEmulation waits for the old thread to actually finish before a new
    // one can start, so a rapid stop->start can never run two CPU slices in
    // parallel.  The thread records its exited generation under this condition.
    NSCondition *_loopExitCondition;
    // Generation of the thread we launched (main-thread only) and the last
    // generation that actually exited (protected by _loopExitCondition).
    // Tracking generations avoids a stale thread's late exit clearing the
    // flag for a newer thread after a wait timeout.
    unsigned long long _threadGeneration;
    unsigned long long _threadExitedGeneration;
    // Main-thread-only: NO means there is no launched thread to wait for,
    // which is also the state on first launch.
    BOOL _threadLaunched;
    // Monotonic generation, bumped on every start/stop.  Each simulation thread
    // captures the generation it was launched with and exits as soon as a newer
    // generation appears, so a quick stop->start can't leave two threads alive
    // (a shared bool flag would be seen as true again by the old sleeping thread).
    std::atomic<unsigned long long> _loopGeneration;
    BOOL _started;
    BOOL _stoppedForPowerOff;
    CGRect _lcdPixelRect;
    // Layout orientation of the toolbar; -1 = not laid out yet.  Only remake
    // constraints when it actually flips to avoid work every layout pass.
    NSInteger _toolbarLandscape;
}
@property (nonatomic, strong) LWWQXArchive *archive;
@property (nonatomic, strong) LWWQXMachineBackend *backend;
@property (nonatomic, strong) LWAudioOutput *audioOutput;
@property (nonatomic, strong) UIView *machineView;
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) LWWQXLCDView *lcdView;
@property (nonatomic, strong) NSMutableArray<NSValue *> *keySpecs;
@property (nonatomic, strong) NSMutableArray<UIButton *> *keyButtons;
// Translucent strip above the photo for emulator-only actions (the photo
// itself only contains real machine keys).
@property (nonatomic, strong) UIView *toolbar;
@property (nonatomic, strong) UIStackView *toolbarStack;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, UIButton *> *toolbarButtons;
@end

@implementation LWRealMachineDisplayViewController

- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    if (self = [super init]) {
        self.archive = archive;
        self.keySpecs = [NSMutableArray array];
        self.keyButtons = [NSMutableArray array];
        self.toolbarButtons = [NSMutableDictionary dictionary];
        _toolbarLandscape = -1;
        _loopGeneration.store(0);
        _loopExitCondition = [[NSCondition alloc] init];
        _threadGeneration = 0;
        _threadExitedGeneration = kNoThreadExited;
        _threadLaunched = NO;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Nav-bar visibility is handled in viewWillAppear so it can ride the push
    // transition; setting it here (before the transition starts) makes it snap.
    self.view.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1.0];

    self.backend = [LWWQXMachineBackend machineWithArchive:self.archive];
    [self.backend initializeCore];

    [self setupMachineUI];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleResume:)
                                                 name:@"LWEmulatorResumeNotification"
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleSuspend:)
                                                 name:@"LWEmulatorSuspendNotification"
                                               object:nil];

    [self startEmulation];
}

- (BOOL)prefersStatusBarHidden {
    // Full-screen emulator view; matches LWWQXRootViewController.
    return YES;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    // Invalidate every launched thread by advancing the generation.
    _loopGeneration.fetch_add(1);
}

#pragma mark - Photo + touch overlay

- (void)setupMachineUI {
    BOOL nc3000 = (self.archive.machine == 1);
    NSString *imageName = nc3000 ? @"NC3000" : @"NC1020";
    UIImage *image = [UIImage imageNamed:imageName];

    self.machineView = [[UIView alloc] initWithFrame:CGRectZero];
    self.machineView.backgroundColor = [UIColor clearColor];
    [self.view addSubview:self.machineView];

    self.imageView = [[UIImageView alloc] initWithImage:image];
    self.imageView.contentMode = UIViewContentModeScaleAspectFit;
    self.imageView.userInteractionEnabled = NO;
    [self.machineView addSubview:self.imageView];

    // LCD and every touch target come from contour detection on the photo.
    _lcdPixelRect = nc3000 ? kLWRealLCDRectNC3000 : kLWRealLCDRectNC1020;
    self.lcdView = [[LWWQXLCDView alloc] initWithFrame:CGRectZero];
    self.lcdView.userInteractionEnabled = NO;
    [self.machineView addSubview:self.lcdView];

    const LWRealKeySpec *specs = nc3000 ? kLWRealKeysNC3000 : kLWRealKeysNC1020;
    NSInteger count = nc3000 ? kLWRealKeyCountNC3000 : kLWRealKeyCountNC1020;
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
    for (LWKeyItem *item in items) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        [button setupStyle:item.buttonStyle];
        [button setTitle:item.title forState:UIControlStateNormal];
        button.tag = item.keyCode;
        self.toolbarButtons[@(item.keyCode)] = button;
        [button addTarget:self action:@selector(toolButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [stack addArrangedSubview:button];
    }
    self.toolbarStack = stack;
    [self.toolbar addSubview:stack];
    [self applyToolbarStateTitles];
}

/// Lay the action strip out for the current orientation.  Landscape keeps the
/// original left vertical strip (the scaled photo leaves side margins there);
/// portrait moves it to a horizontal strip above the photo so it no longer
/// covers the display area, which fills the width in portrait.
- (void)updateToolbarLayoutForBounds:(CGRect)bounds {
    BOOL landscape = CGRectGetWidth(bounds) >= CGRectGetHeight(bounds);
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

    UIView *safe = self.view.lw_safeAreaLayoutGuide ?: self.view;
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

- (void)requestLoadState {
    if (![self.backend hasSavedState]) {
        [MBProgressHUD lw_showMessageThenHide:@"没有存档" toView:self.view];
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"恢复存档？"
                                                                   message:@"当前未保存的进度将会丢失。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"读档" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [self.backend loadState];
        [self.lcdView setNeedsDisplay];
        [MBProgressHUD lw_showMessageThenHide:@"已读档" toView:self.view];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)toolButtonTapped:(UIButton *)sender {
    switch (sender.tag) {
        case kWQXCustomKeyCodeSave:
            [self.backend saveState];
            [MBProgressHUD lw_showMessageThenHide:@"保存完毕" toView:self.view];
            break;
        case kWQXCustomKeyCodeLoad:
            [self requestLoadState];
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

- (void)waitForLoopThreadExit {
    if (!_threadLaunched) return;
    unsigned long long expected = _threadGeneration;
    [_loopExitCondition lock];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
    while ((_threadExitedGeneration == kNoThreadExited || _threadExitedGeneration < expected) &&
           [_loopExitCondition waitUntilDate:deadline]) {}
    BOOL exited = (_threadExitedGeneration != kNoThreadExited && _threadExitedGeneration >= expected);
    [_loopExitCondition unlock];
    if (!exited) NSLog(@"lw0717: simulation thread did not exit before restart");
    _threadLaunched = NO;
    _loopThread = nil;
}

- (void)startEmulation {
    if (_started) return;
    [self waitForLoopThreadExit];
    _started = YES;
    _stoppedForPowerOff = NO;
    [self.lcdView setBackend:self.backend];
    [self.lcdView setNeedsDisplay];
    [self applyToolbarStateTitles];

    // NC3000 with a loaded DSP firmware produces audio; drive it just like the
    // main simulator does.
    if (self.backend.hasAudio && !self.audioOutput) {
        self.audioOutput = [[LWAudioOutput alloc] initWithBackend:self.backend muted:self.archive.muted];
        [self.audioOutput start];
    }

    // Each run gets its own generation.  A stale thread whose generation no
    // longer matches will exit at its next loop check instead of running in
    // parallel with the fresh thread after a rapid stop->start.
    unsigned long long generation = _loopGeneration.load();
    _threadGeneration = generation;
    _loopThread = [[NSThread alloc] initWithTarget:self
                                          selector:@selector(loopCallback:)
                                            object:@(generation)];
    [_loopThread start];
    _threadLaunched = YES;
}

- (void)stopEmulationWithSaveState:(BOOL)saveState {
    if (!_started) return;
    _started = NO;
    // Invalidate the current thread by advancing the generation.
    _loopGeneration.fetch_add(1);
    [self waitForLoopThreadExit];

    [self.audioOutput stop];
    self.audioOutput = nil;

    // Persist progress to the AUTO file when suspended/covered, so it never
    // overwrites the manual Save/Load snapshot.  Explicit power-off must not
    // save: the firmware has already blanked the LCD for shutdown.
    if (saveState) {
        [self.backend saveStateAuto];
    }
}

- (void)stopEmulation {
    [self stopEmulationWithSaveState:YES];
}

- (void)loopCallback:(NSNumber *)generationArg {
    unsigned long long generation = [generationArg unsignedLongLongValue];
    // Only the atomic generation is read here; reading the non-atomic _started
    // from the simulation thread would be a data race.  Every stop advances the
    // generation, so a stale thread always sees a mismatch and exits.
    while (_loopGeneration.load() == generation) {
        [self.backend runTimeSlice:20];
        // Only post a redraw for frames where the LCD actually changed; see
        // LWWQXMachineBackend for the dirty-flag lifecycle.
        if ([self.backend hasLcdChanges]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_loopGeneration.load() == generation) {
                    [self.lcdView setNeedsDisplay];
                }
            });
        }
        [NSThread sleepForTimeInterval:0.02];
    }
    [_loopExitCondition lock];
    // A stale thread may exit after a wait timeout.  Never let it rewind the
    // recorded exit generation of a newer thread.
    if (_threadExitedGeneration == kNoThreadExited || generation > _threadExitedGeneration) {
        _threadExitedGeneration = generation;
    }
    [_loopExitCondition signal];
    [_loopExitCondition unlock];
}

- (void)handleSuspend:(NSNotification *)notification {
    if (_started) [self stopEmulation];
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
            [nav.navigationBar setHidden:YES];
        } completion:nil];
    } else {
        [nav.navigationBar setHidden:YES];
    }
    if (!_stoppedForPowerOff) [self startEmulation];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self stopEmulation];
}

#pragma mark - Keys

- (void)keyDown:(UIButton *)sender {
    if (sender.tag < kWQXCustomKeyCodeBegin) {
        // Power key: snapshot the AUTO file before shutdown blanks the LCD.
        if (sender.tag == 0x0F || sender.tag == kWQXNC3000KeyPower) {
            [self.backend saveStateAuto];
        }
        [self.backend setKey:(uint8_t)sender.tag down:YES];
    }
}

- (void)keyUp:(UIButton *)sender {
    NSInteger code = sender.tag;
    if (code < kWQXCustomKeyCodeBegin) {
        [self.backend setKey:(uint8_t)code down:NO];
    }
    if (code == 0x0F || code == kWQXNC3000KeyPower) {
        _stoppedForPowerOff = YES;
        // Power-off: keep the last saved working screen for next launch.
        [self stopEmulationWithSaveState:NO];
        [self.navigationController popViewControllerAnimated:YES];
    }
}

@end

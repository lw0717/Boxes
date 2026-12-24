//
//  LWWQXLCDDirtyTests.m
//  BoxesTests
//
//  Verifies that the backend only reports an LCD change when the emulated
//  screen actually changed, and that an acknowledgement clears the flag only
//  when the buffer it refers to is still current.
//

#import <XCTest/XCTest.h>
#import "LWWQXMachineBackend.h"
#import "LWWQXMachineBackend+Subclassing.h"
#import "LWWQXLCDView.h"
#import <string.h>
#include <stdatomic.h>

@interface LWWQFakeLCDBackend : LWWQXMachineBackend {
    uint8_t _lcd[LWWQX_LCD_MAX_BYTES];
    BOOL _grey;
    atomic_bool _sleeping;
}
@property (nonatomic, assign) BOOL failNextCopy;
- (void)setLCDByte:(uint8_t)value at:(size_t)index;
- (void)setGreyMode:(BOOL)grey;
- (void)setMachineSleeping:(BOOL)sleeping;
@end

@implementation LWWQFakeLCDBackend
- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    if (self = [super initWithArchive:archive]) {
        atomic_init(&_sleeping, false);
    }
    return self;
}

- (BOOL)hasAudioImpl { return NO; }
- (BOOL)isMachineSleepingImpl { return atomic_load(&_sleeping) ? YES : NO; }
- (void)initializeCoreImpl {}
- (void)runTimeSliceImpl:(size_t)milliseconds {}
- (void)setKeyImpl:(uint8_t)keyCode down:(BOOL)down {
    // NC1020's core sets `slept` on power keydown.  The fake mirrors it so the
    // power-off overlay suppression can be tested at the backend boundary.
    if (keyCode == 0x0F && down) {
        atomic_store(&_sleeping, true);
    }
}
- (void)loadStateImpl {}
- (void)saveStateImpl {}
- (BOOL)hasSavedStateImpl { return NO; }
- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames { return 0; }
- (uint32_t)audioSampleRateImpl { return 0; }

- (BOOL)copyLcdBuffer:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    if (_failNextCopy) {
        _failNextCopy = NO;
        return NO;
    }
    return [super copyLcdBuffer:buffer greyMode:outGreyMode];
}

- (BOOL)copyLcdBufferImpl:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    size_t bytes = _grey ? LWWQX_LCD_MAX_BYTES : 1600;
    memcpy(buffer, _lcd, bytes);
    if (outGreyMode) *outGreyMode = _grey;
    return YES;
}

- (void)setLCDByte:(uint8_t)value at:(size_t)index {
    if (index < LWWQX_LCD_MAX_BYTES) _lcd[index] = value;
}
- (void)setGreyMode:(BOOL)grey { _grey = grey; }
- (void)setMachineSleeping:(BOOL)sleeping {
    atomic_store(&_sleeping, sleeping ? true : false);
}
@end

@interface LWWQXLCDDirtyTests : XCTestCase
@property (nonatomic, strong) LWWQFakeLCDBackend *backend;
@end

@implementation LWWQXLCDDirtyTests

- (void)setUp {
    [super setUp];
    self.backend = [[LWWQFakeLCDBackend alloc] initWithArchive:nil];
}

- (void)tearDown {
    self.backend = nil;
    [super tearDown];
}

- (void)testIdleSlicesDoNotReportChanges {
    [self.backend runTimeSlice:20];
    XCTAssertTrue([self.backend hasLcdChanges], @"first slice must paint once");

    uint8_t buffer[LWWQX_LCD_MAX_BYTES];
    BOOL grey = NO;
    XCTAssertTrue([self.backend copyLcdBuffer:buffer greyMode:&grey]);
    [self.backend acknowledgeLcdChangesWithBuffer:buffer greyMode:grey];
    XCTAssertFalse([self.backend hasLcdChanges]);

    for (int i = 0; i < 5; ++i) {
        [self.backend runTimeSlice:20];
        XCTAssertFalse([self.backend hasLcdChanges],
                       @"unchanged LCD must not schedule a redraw");
    }
}

- (void)testChangedPixelMarksDirtyAndAcknowledgementClearsIt {
    [self.backend runTimeSlice:20];
    uint8_t buffer[LWWQX_LCD_MAX_BYTES];
    BOOL grey = NO;
    [self.backend copyLcdBuffer:buffer greyMode:&grey];
    [self.backend acknowledgeLcdChangesWithBuffer:buffer greyMode:grey];

    [self.backend setLCDByte:0xFF at:7];
    [self.backend runTimeSlice:20];
    XCTAssertTrue([self.backend hasLcdChanges]);

    XCTAssertTrue([self.backend copyLcdBuffer:buffer greyMode:&grey]);
    [self.backend acknowledgeLcdChangesWithBuffer:buffer greyMode:grey];
    XCTAssertFalse([self.backend hasLcdChanges]);
}

- (void)testGreyModeToggleMarksDirty {
    [self.backend runTimeSlice:20];
    uint8_t buffer[LWWQX_LCD_MAX_BYTES];
    BOOL grey = NO;
    [self.backend copyLcdBuffer:buffer greyMode:&grey];
    [self.backend acknowledgeLcdChangesWithBuffer:buffer greyMode:grey];
    XCTAssertFalse([self.backend hasLcdChanges]);

    [self.backend setGreyMode:YES];
    [self.backend runTimeSlice:20];
    XCTAssertTrue([self.backend hasLcdChanges],
                  @"mode switch must repaint even if bytes look identical");
}

- (void)testSleepTransitionMarksDirtyAndAcknowledgementClearsIt {
    [self.backend runTimeSlice:20];
    uint8_t buffer[LWWQX_LCD_MAX_BYTES];
    BOOL grey = NO;
    [self.backend copyLcdBuffer:buffer greyMode:&grey];
    [self.backend acknowledgeLcdChangesWithBuffer:buffer greyMode:grey machineSleeping:NO];
    XCTAssertFalse([self.backend hasLcdChanges]);
    XCTAssertFalse([self.backend isMachineSleeping]);

    [self.backend setMachineSleeping:YES];
    [self.backend runTimeSlice:20];
    XCTAssertTrue([self.backend isMachineSleeping]);
    XCTAssertTrue([self.backend hasLcdChanges],
                  @"sleep state must repaint even if LCD bytes are identical");

    [self.backend copyLcdBuffer:buffer greyMode:&grey];
    [self.backend acknowledgeLcdChangesWithBuffer:buffer
                                         greyMode:grey
                                  machineSleeping:YES];
    XCTAssertFalse([self.backend hasLcdChanges]);

    [self.backend setMachineSleeping:NO];
    [self.backend runTimeSlice:20];
    XCTAssertFalse([self.backend isMachineSleeping]);
    XCTAssertTrue([self.backend hasLcdChanges],
                  @"wake must repaint to remove the overlay");
}

- (void)testPowerKeydownDoesNotReportSleep {
    [self.backend runTimeSlice:20];
    uint8_t buffer[LWWQX_LCD_MAX_BYTES];
    BOOL grey = NO;
    [self.backend copyLcdBuffer:buffer greyMode:&grey];
    [self.backend acknowledgeLcdChangesWithBuffer:buffer greyMode:grey machineSleeping:NO];
    XCTAssertFalse([self.backend hasLcdChanges]);

    [self.backend setKey:0x0F down:YES];
    XCTAssertFalse([self.backend isMachineSleeping],
                  @"explicit power-off must not show the sleep overlay");
    XCTAssertFalse([self.backend hasLcdChanges],
                  @"power-off sleep transition must not schedule a redraw");

    [self.backend setKey:0x0F down:NO];
    [self.backend runTimeSlice:20];
    XCTAssertFalse([self.backend isMachineSleeping]);
}

- (void)testStaleAcknowledgementDoesNotClearNewerChange {
    [self.backend runTimeSlice:20];
    uint8_t stale[LWWQX_LCD_MAX_BYTES];
    BOOL grey = NO;
    [self.backend copyLcdBuffer:stale greyMode:&grey];
    [self.backend acknowledgeLcdChangesWithBuffer:stale greyMode:grey];
    XCTAssertFalse([self.backend hasLcdChanges]);

    [self.backend setLCDByte:0x5A at:11];
    [self.backend runTimeSlice:20];
    XCTAssertTrue([self.backend hasLcdChanges]);

    // Acknowledge with the buffer from before the change: must NOT clear.
    [self.backend acknowledgeLcdChangesWithBuffer:stale greyMode:grey];
    XCTAssertTrue([self.backend hasLcdChanges],
                  @"a stale acknowledge must not swallow a newer change");
}

/// A fresh LCDView (e.g. after switching keyboard layouts) has no cached frame
/// to fall back on. If its first copyLcdBuffer: fails, it must schedule a
/// retry so a static screen does not stay blank indefinitely.
- (void)testFreshLCDViewRetriesInitialDrawAfterFailedCopy {
    [self.backend setLCDByte:0xFF at:0];
    self.backend.failNextCopy = YES;

    LWWQXLCDView *lcd = [[LWWQXLCDView alloc] initWithFrame:CGRectMake(0, 0, 160, 80)];
    lcd.backend = self.backend;
    XCTAssertFalse([[lcd valueForKey:@"_lastDrawValid"] boolValue]);

    [lcd drawRect:lcd.bounds];
    XCTAssertFalse([[lcd valueForKey:@"_lastDrawValid"] boolValue],
                   @"failed first copy must not mark the frame valid");

    XCTestExpectation *retry = [self expectationWithDescription:@"initial draw retry"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [retry fulfill]; });
    [self waitForExpectationsWithTimeout:1.0 handler:nil];
    XCTAssertTrue(lcd.layer.needsDisplay, @"fresh view must schedule a redraw retry");

    [lcd drawRect:lcd.bounds];
    XCTAssertTrue([[lcd valueForKey:@"_lastDrawValid"] boolValue],
                  @"retry must draw a valid frame once the copy succeeds");
}

@end

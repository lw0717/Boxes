//
//  LWWQXMachineBackend.h
//  nc1020
//
//  Abstract base for every emulator backend.  The rest of the app talks to
//  this class only; the concrete core (NC1020 / NC3000) is chosen once by the
//  factory below, so no call site needs to know which machine is running.
//
//  The public methods are template methods: the base serializes access with
//  its recursive lock, then forwards to the subclass `Impl` methods declared
//  in LWWQXMachineBackend+Subclassing.h.  Do not override the public methods.
//

#import <Foundation/Foundation.h>
#import <stddef.h>
#import <stdint.h>
#import "LWWQXArchive.h"

/// Posted on the main queue when a core requests shutdown (BBK4980 BRK_HOOK
/// when a .gam exits). `object` is the backend instance. Emulator view
/// controllers should stop and dismiss rather than showing a frozen LCD.
FOUNDATION_EXPORT NSNotificationName const LWWQXBackendDidRequestShutdownNotification;

/// Largest LCD snapshot returned by `copyLcdBuffer:` (NC3000 4-grey mode).
#define LWWQX_LCD_MAX_BYTES 3200

@interface LWWQXMachineBackend : NSObject

/// Create the backend matching `archive.machine`.  This is the ONLY place
/// that asks which machine an archive belongs to.
+ (instancetype)machineWithArchive:(LWWQXArchive *)archive;

/// Single source of truth for the hardware power key code: 0x0F on NC1020,
/// 0x44 on NC3000 (where 0x0F is the unrelated 发音暂停 key), 0x00 on BBK4980.
/// UI layers should use this instead of embedding machine-specific literals.
+ (uint8_t)powerKeyCodeForMachine:(LWWQXMachineType)machine;

/// Whether `keyCode` is the power key on `machine`, derived from
/// `powerKeyCodeForMachine:`.
+ (BOOL)isPowerKeyCode:(uint8_t)keyCode machine:(LWWQXMachineType)machine;

/// Designated initializer for subclasses.  Prefer `machineWithArchive:`.
- (instancetype)initWithArchive:(LWWQXArchive *)archive;

/// Whether a real 061.dat DSP firmware was loaded (NC3000 only).
@property (nonatomic, readonly) BOOL hasAudio;

/// Native LCD pixel size. 160x80 for NC1020/NC3000, 159x96 for BBK4980.
/// The LCD view uses this to build its pixel buffer and image mask.
- (CGSize)lcdPixelSize;

/// Load dumps / inject firmware and reset the core.  Call once before the loop.
- (void)initializeCore;

/// NO when the concrete core failed to initialize (e.g. missing/invalid
/// firmware).  Defaults to YES; BBK4980 overrides with the bridge result.
@property (nonatomic, readonly) BOOL coreInitialized;

- (void)runTimeSlice:(size_t)milliseconds;
- (void)setKey:(uint8_t)keyCode down:(BOOL)down;

/// Speed control shared by both cores.  When enabled NC1020 uses its built-in
/// 20x timer speed-up and NC3000 runs at 4x via the bridge.  Thread-safe: the
/// UI sets it on the main thread while the simulation thread reads it.
/// Initial value comes from the archive; persistence is the caller's job
/// (see LWWQXArchive.speedUp), so this stays a pure runtime toggle.
- (void)setSpeedUp:(BOOL)speedUp;
- (BOOL)isSpeedUp;

// Copies the LCD into `buffer` (capacity >= LWWQX_LCD_MAX_BYTES bytes) and
// reports, via `outGreyMode`, whether the data is 4-grey 2bpp (YES) or 1bpp
// (NO).  Both are captured under one lock so the mode cannot change between
// copy and decode.  This method is a pure read: it does NOT clear the dirty
// flag (see `acknowledgeLcdChangesWithBuffer:greyMode:`).
- (BOOL)copyLcdBuffer:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode;

/// Mark the change flag as consumed after the caller has drawn the buffer it
/// previously obtained from `copyLcdBuffer:`.  The flag is only cleared when
/// the backend's current LCD still matches that buffer, so a change made
/// between the copy and this call is never lost.  Uses tryLock and silently
/// does nothing if the simulation thread holds the lock.
- (void)acknowledgeLcdChangesWithBuffer:(const uint8_t *)buffer greyMode:(BOOL)greyMode;
/// Variant used by the LCD view: the dirty flag is only cleared when both the
/// pixels and the sleep state still match what the view just drew.
- (void)acknowledgeLcdChangesWithBuffer:(const uint8_t *)buffer
                              greyMode:(BOOL)greyMode
                       machineSleeping:(BOOL)machineSleeping;

/// YES when the LCD changed since the last acknowledged draw.
/// Safe to call from the simulation thread; it is an atomic read with no lock.
/// The emulation loop uses this to avoid posting a main-thread redraw for
/// frames where the emulated screen is unchanged.
- (BOOL)hasLcdChanges;

/// YES while the emulated machine is in firmware sleep / clock-off.
/// Safe to read from the UI thread; the backend refreshes this after every
/// core slice and marks the LCD dirty when the state changes.
- (BOOL)isMachineSleeping;
/// Manual snapshot: the file written/read by the toolbar Save/Load buttons.
- (void)loadState;
/// Restore the auto-resume snapshot (for the "回到上次进度" action).
- (void)loadAutoState;
- (void)saveState;
/// Error-reporting variants used by the UI.  NO means nothing was written;
/// the error explains which file failed.  The void variants remain for
/// callers that do not surface errors (and for test backends).
- (BOOL)saveStateWithError:(NSError **)error;
/// Multi-slot manual snapshot at an arbitrary path relative to Documents.
/// The backend pairs it with the machine-specific flash sidecar (NC3000/4980)
/// and serialises access with the same lock as the legacy save/load methods.
- (BOOL)saveStateToRelativePath:(NSString *)relativeStatePath error:(NSError **)error;
- (void)loadStateFromRelativePath:(NSString *)relativeStatePath;
/// Error-reporting read variants used by the snapshot manager. NO means the
/// snapshot (or its paired flash sidecar) was unreadable and the emulator was
/// not updated; the error explains which file failed.
- (BOOL)loadStateFromRelativePath:(NSString *)relativeStatePath error:(NSError **)error;
- (BOOL)loadAutoStateWithError:(NSError **)error;
/// Auto-resume snapshot: written when the emulator is suspended/covered.
/// Kept in a separate file so it never overwrites the manual snapshot.
- (void)saveStateAuto;
- (BOOL)saveStateAutoWithError:(NSError **)error;
/// YES when a game image (.gam) was actually loaded into the running core.
/// The UI uses this rather than archive.hasGamFile so a corrupt/unloadable
/// .gam does not hide the machine's system function keys.
- (BOOL)hasActiveGam;
/// YES when a manual state file exists for this archive yet.
- (BOOL)hasSavedState;
/// YES when an auto-resume state file exists for this archive.
- (BOOL)hasAutoState;

// Audio (NC3000).  Returned sample rate is the mixer's fixed output rate.
// Called from the realtime audio thread and intentionally NOT wrapped in the
// base lock: the core's audio queue has its own mutex.
- (size_t)readAudio:(int16_t *)out frames:(size_t)frames;
- (uint32_t)audioSampleRate;

/// Diagnostic snapshot shared by all three machines: firmware entries,
/// startup resume candidates, LCD health counters and blank-screen suspicion.
- (NSDictionary *)diagnosticSnapshot;
/// YES when only uniform LCD frames (or failed copies) have been produced for
/// several seconds while the machine is not asleep.
- (BOOL)hasSuspectedBlankLCD;

@end

/// YES when every pixel decoded from `buffer` has the same alpha level.
/// Works for both 1bpp (1600/1920 bytes) and NC3000 4-grey 2bpp (3200 bytes),
/// independent of the core's LCD polarity. Exposed for unit tests.
FOUNDATION_EXPORT BOOL LWLCDBufferIsUniform(const uint8_t *buffer, size_t bytes, BOOL greyMode);

/// Build one diagnostic firmware entry for a path relative to Documents.
/// Uses a first-4KB SHA-256 + size + mtime fingerprint (no full-dump hashing).
FOUNDATION_EXPORT NSDictionary *LWDiagFirmwareEntry(NSString *slot, NSString *relativePath);

//
//  LWWQXMachineBackend+Subclassing.h
//  nc1020
//
//  Internal contract between the LWWQXMachineBackend base class and its
//  concrete subclasses.  NOT part of the public app interface: only the
//  backend base/implementation files and the two machine subclasses import it.
//
//  Subclasses override the `Impl` methods; the base's public template methods
//  hold the recursive lock (except audio, which keeps the core's own mutex).
//

#import "LWWQXMachineBackend.h"
#import "LWRuntimeProbe.h"

FOUNDATION_EXPORT NSDictionary *LWDiagProbeDictionary(LWRuntimeProbeData probe);

@class LWWQXArchive;

@interface LWWQXMachineBackend (Subclassing)

/// The archive this backend was created for (readonly for subclasses).
@property (nonatomic, strong, readonly) LWWQXArchive *archive;

/// Current speed state, read by subclasses from the simulation thread.
@property (nonatomic, readonly) BOOL speedUp;

/// Subclasses must override every method below.  The base implementations
/// raise an exception so a missing override fails loudly in development.
/// `isMachineSleepingImpl` is the exception: it defaults to NO for test
/// backends and machines that have no sleep state.
- (BOOL)hasAudioImpl;
- (BOOL)isMachineSleepingImpl;

/// Number of bytes in a 1bpp LCD snapshot. Defaults to 1600 (160x80).
/// BBK4980 overrides with 1920 (159x96 -> 20 bytes/row * 96).
- (size_t)lcd1bppBytesImpl;
/// Native LCD pixel size. Defaults to 160x80; BBK4980 overrides with 159x96.
- (CGSize)lcdPixelSizeImpl;
- (void)initializeCoreImpl;
- (void)runTimeSliceImpl:(size_t)milliseconds;
- (void)setKeyImpl:(uint8_t)keyCode down:(BOOL)down;
- (BOOL)copyLcdBufferImpl:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode;
- (void)loadStateImpl;
- (void)saveStateImpl;
- (void)saveStateAutoImpl;
- (BOOL)hasSavedStateImpl;

// Optional error-aware overrides.  Default implementations delegate to the
// void hooks above and report success, so existing test backends keep working.
- (BOOL)saveStateImplWithError:(NSError **)error;
- (BOOL)saveStateToRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error;
- (void)loadStateFromRelativePathImpl:(NSString *)relativeStatePath;
- (BOOL)loadStateFromRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error;
- (BOOL)saveStateAutoImplWithError:(NSError **)error;
- (void)loadAutoStateImpl;
- (BOOL)loadAutoStateImplWithError:(NSError **)error;
/// Point the core's session state/NOR/overlay paths back at this archive's
/// AUTO slot without touching any files (restores path isolation after a
/// slot-targeted load/save, or after tests that changed session paths).
- (void)syncSessionPathToAuto;
- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames;
- (uint32_t)audioSampleRateImpl;

/// Optional diagnostic context for the base class. Returns a dictionary with:
///   @"firmware": @[ @{ @"slot": NSString, @"name": NSString,
///                      @"exists": @(BOOL), @"size": @(bytes),
///                      @"fingerprint": NSString }, ... ],
///   @"extras":   @{ NSString: NSObject, ... }
/// Default implementation returns an empty dictionary.
- (NSDictionary *)diagnosticContext;

/// Record one startup resume candidate in the unified diagnostic format.
/// The base implementation writes BOOT_RESUME_CANDIDATE and remembers the
/// last candidate for -diagnosticSnapshot.
- (void)recordResumeCandidate:(NSString *)relativeStatePath
                    stateSize:(unsigned long long)stateSize
                      stateOK:(BOOL)stateOK
                  sidecarName:(nullable NSString *)sidecarName
                  sidecarSize:(unsigned long long)sidecarSize
                    sidecarOK:(BOOL)sidecarOK
                       loaded:(BOOL)loaded;

/// Optional read-only runtime probe (pc/ticks/lcdAddr/lcdMask/flags), called
/// under the base lock only when detailed diagnostics is enabled. Return nil
/// when the core has no probe.
- (nullable NSDictionary *)runtimeProbeImpl;

@end

//
//  LWArchiveSortSettings.m
//  Boxes
//

#import "LWArchiveSortSettings.h"
#import "LWWQXArchive.h"

NSNotificationName const LWArchiveSortSettingsDidChangeNotification = @"LWArchiveSortSettingsDidChangeNotification";

static NSString * const LWArchiveSortModeUserDefaultsKey = @"LWArchiveSortMode";
static NSString * const LWArchiveSortAscendingUserDefaultsKey = @"LWArchiveSortAscending";

@interface LWArchiveSortSettings ()
@property (nonatomic, strong) NSUserDefaults *defaults;
@property (nonatomic, assign, readwrite) LWArchiveSortMode mode;
@property (nonatomic, assign, readwrite) BOOL ascending;
@end

@implementation LWArchiveSortSettings

+ (instancetype)sharedSettings {
    static LWArchiveSortSettings *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] initWithDefaults:NSUserDefaults.standardUserDefaults];
    });
    return instance;
}

- (instancetype)init {
    return [self initWithDefaults:NSUserDefaults.standardUserDefaults];
}

- (instancetype)initWithDefaults:(NSUserDefaults *)defaults {
    if (self = [super init]) {
        _defaults = defaults ?: NSUserDefaults.standardUserDefaults;
        id storedMode = [_defaults objectForKey:LWArchiveSortModeUserDefaultsKey];
        NSInteger rawMode = [storedMode respondsToSelector:@selector(integerValue)]
            ? [storedMode integerValue] : LWArchiveSortModeName;
        _mode = [self.class isValidMode:rawMode] ? (LWArchiveSortMode)rawMode : LWArchiveSortModeName;

        id storedAscending = [_defaults objectForKey:LWArchiveSortAscendingUserDefaultsKey];
        // `objectForKey:` distinguishes "never set" from stored NO. When only
        // the mode was persisted externally, use that mode's natural default
        // direction (Recent -> newest-first, others -> ascending).
        BOOL defaultAscending = (_mode != LWArchiveSortModeRecent);
        _ascending = storedAscending ? [_defaults boolForKey:LWArchiveSortAscendingUserDefaultsKey] : defaultAscending;
    }
    return self;
}

+ (BOOL)isValidMode:(NSInteger)mode {
    return mode == LWArchiveSortModeName || mode == LWArchiveSortModeMachine ||
           mode == LWArchiveSortModeRecent;
}

- (void)setMode:(LWArchiveSortMode)mode {
    if (![self.class isValidMode:mode]) return;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setMode:mode];
        });
        return;
    }
    // Re-selecting the already-active mode is a no-op and keeps the user's
    // chosen direction (direction is controlled by the 排列顺序 actions).
    if (_mode == mode) return;
    BOOL defaultAscending = (mode != LWArchiveSortModeRecent);
    _mode = mode;
    _ascending = defaultAscending;
    [self persistAndNotify];
}

- (void)setAscending:(BOOL)ascending {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setAscending:ascending];
        });
        return;
    }
    if (_ascending == ascending) return;
    _ascending = ascending;
    [self persistAndNotify];
}

- (void)persistAndNotify {
    [self.defaults setInteger:self.mode forKey:LWArchiveSortModeUserDefaultsKey];
    [self.defaults setBool:self.ascending forKey:LWArchiveSortAscendingUserDefaultsKey];
    [self.defaults synchronize];
    [NSNotificationCenter.defaultCenter postNotificationName:LWArchiveSortSettingsDidChangeNotification
                                                      object:self];
}

+ (NSString *)titleForMode:(LWArchiveSortMode)mode {
    switch (mode) {
        case LWArchiveSortModeMachine: return @"机型";
        case LWArchiveSortModeRecent:  return @"最近使用";
        case LWArchiveSortModeName:
        default:                       return @"名称";
    }
}

+ (NSString *)titleForAscending:(BOOL)ascending mode:(LWArchiveSortMode)mode {
    if (mode == LWArchiveSortModeRecent) {
        return ascending ? @"最早优先" : @"最近优先";
    }
    return ascending ? @"升序" : @"降序";
}

#pragma mark - Sorting

static NSComparisonResult LWFlipComparison(NSComparisonResult result) {
    if (result == NSOrderedAscending) return NSOrderedDescending;
    if (result == NSOrderedDescending) return NSOrderedAscending;
    return result;
}

static NSComparisonResult LWCompareNames(NSString *a, NSString *b) {
    if (a == b) return NSOrderedSame;
    if (!a.length && !b.length) return NSOrderedSame;
    if (!a.length) return NSOrderedAscending;
    if (!b.length) return NSOrderedDescending;
    NSComparisonResult cmp = [a localizedStandardCompare:b];
    // Fall back to literal comparison so case/punctuation ties are deterministic.
    if (cmp == NSOrderedSame) cmp = [a compare:b options:NSLiteralSearch];
    return cmp;
}

- (NSComparisonResult)compareArchive:(LWWQXArchive *)a withArchive:(LWWQXArchive *)b {
    if (a == b) return NSOrderedSame;
    NSString *nameA = a.name ?: @"";
    NSString *nameB = b.name ?: @"";

    switch (self.mode) {
        case LWArchiveSortModeMachine: {
            NSInteger ma = a.machine;
            NSInteger mb = b.machine;
            if (ma != mb) {
                NSComparisonResult cmp = (ma < mb) ? NSOrderedAscending : NSOrderedDescending;
                return self.ascending ? cmp : LWFlipComparison(cmp);
            }
            // Same machine: keep name order stable ascending.
            return LWCompareNames(nameA, nameB);
        }
        case LWArchiveSortModeRecent: {
            NSTimeInterval ta = a.lastOpenedDate.timeIntervalSince1970;
            NSTimeInterval tb = b.lastOpenedDate.timeIntervalSince1970;
            BOOL hasA = (a.lastOpenedDate != nil);
            BOOL hasB = (b.lastOpenedDate != nil);
            // Never-opened archives always sit at the bottom in both directions.
            if (hasA != hasB) return hasA ? NSOrderedAscending : NSOrderedDescending;
            if (hasA && hasB && ta != tb) {
                NSComparisonResult cmp = (ta < tb) ? NSOrderedAscending : NSOrderedDescending;
                return self.ascending ? cmp : LWFlipComparison(cmp);
            }
            return LWCompareNames(nameA, nameB);
        }
        case LWArchiveSortModeName:
        default: {
            NSComparisonResult cmp = LWCompareNames(nameA, nameB);
            return self.ascending ? cmp : LWFlipComparison(cmp);
        }
    }
}

- (NSArray<NSString *> *)sortedNamesFromArchives:(NSDictionary<NSString *, LWWQXArchive *> *)archives {
    if (!archives.count) return @[];
    LWArchiveSortSettings *settings = self;
    return [archives.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *keyA, NSString *keyB) {
        LWWQXArchive *a = archives[keyA];
        LWWQXArchive *b = archives[keyB];
        NSComparisonResult cmp = [settings compareArchive:a withArchive:b];
        // Ensure total ordering even when two entries share a display name string.
        if (cmp == NSOrderedSame && keyA && keyB) return [keyA compare:keyB];
        return cmp;
    }];
}

@end

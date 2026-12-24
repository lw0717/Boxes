//
//  LWArchiveSortSettings.h
//  Boxes
//
//  App-wide home archive list sort preference, persisted in NSUserDefaults.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class LWWQXArchive;

typedef NS_ENUM(NSInteger, LWArchiveSortMode) {
    LWArchiveSortModeName = 0,     // 名称（默认升序）
    LWArchiveSortModeMachine = 1,  // 机型（同机型内按名称升序）
    LWArchiveSortModeRecent = 2,   // 最近使用（默认最近优先，从未打开的排在最后）
};

/// Posted on the main thread whenever the sort mode or direction changes.
FOUNDATION_EXPORT NSNotificationName const LWArchiveSortSettingsDidChangeNotification;

@interface LWArchiveSortSettings : NSObject

+ (instancetype)sharedSettings;

/// Designated initializer; tests pass an isolated NSUserDefaults instance.
- (instancetype)initWithDefaults:(NSUserDefaults *)defaults;

@property (nonatomic, assign, readonly) LWArchiveSortMode mode;
@property (nonatomic, assign, readonly) BOOL ascending;

/// Switching to a different mode also applies its natural default direction
/// (名称/机型 -> 升序, 最近使用 -> 最近优先), persists both values, and posts the
/// change notification. Re-selecting the current mode is a no-op and keeps the
/// current direction.
- (void)setMode:(LWArchiveSortMode)mode;
- (void)setAscending:(BOOL)ascending;

+ (NSString *)titleForMode:(LWArchiveSortMode)mode;
+ (NSString *)titleForAscending:(BOOL)ascending mode:(LWArchiveSortMode)mode;

/// Returns the dictionary keys of `archives` (name -> LWWQXArchive) in display order.
- (NSArray<NSString *> *)sortedNamesFromArchives:(NSDictionary<NSString *, LWWQXArchive *> *)archives;

/// Comparator for two archives under the current mode and direction.
- (NSComparisonResult)compareArchive:(LWWQXArchive *)a withArchive:(LWWQXArchive *)b;

@end

NS_ASSUME_NONNULL_END

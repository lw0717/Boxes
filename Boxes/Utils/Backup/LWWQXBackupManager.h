//
//  LWWQXBackupManager.h
//  Boxes
//
//  Lightweight backup/restore for the app's Documents directory.  The zip is
//  stored (uncompressed) so no third-party dependency is needed; ROM dumps are
//  already compressed at the file level and copying them verbatim avoids a
//  long CPU-bound deflate on large NAND images.
//

#import <Foundation/Foundation.h>

/// Posted on the main queue after a successful restore.
extern NSNotificationName const LWWQXArchiveBackupDidRestoreNotification;

@interface LWWQXBackupManager : NSObject

/// Zip file name carrying the current date, placed in a temp directory.
+ (NSURL *)suggestedBackupURL;

/// Zips the whole Documents directory (archives, saves, flash overlays and
/// the ROM pool) into `url`.
+ (BOOL)createBackupToURL:(NSURL *)url error:(NSError **)error;

/// Validates a backup, merges its files into Documents and reloads the
/// archive manager.  Never deletes files that are absent from the backup.
+ (BOOL)restoreBackupFromURL:(NSURL *)url error:(NSError **)error;

/// Testable primitives.
+ (BOOL)createZipAtURL:(NSURL *)zipURL fromDirectory:(NSURL *)directory error:(NSError **)error;
+ (BOOL)extractZipAtURL:(NSURL *)zipURL toDirectory:(NSURL *)directory error:(NSError **)error;

@end

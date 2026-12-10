//
//  LWLegacySettingsMigrationTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"

@interface LWLegacySettingsMigrationTests : XCTestCase
@property (nonatomic, strong) NSData *configBackup;
@end

@implementation LWLegacySettingsMigrationTests

/// Same Documents dir LWFileTools uses (sandbox container), without importing
/// the app's file helper, which the test target does not search for.
- (NSString *)configPath {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"config.json"];
}

- (void)setUp {
    [super setUp];
    // The manager writes the real config.json during migration.  Back it up so
    // each test starts and ends with an untouched config (no cross-run pollution).
    self.configBackup = [NSData dataWithContentsOfFile:[self configPath]];
}

- (void)tearDown {
    NSString *path = [self configPath];
    if (self.configBackup) {
        [self.configBackup writeToFile:path options:NSDataWritingAtomic error:nil];
    } else {
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    }
    self.configBackup = nil;
    [super tearDown];
}

- (void)testLegacyGlobalsMigrateIntoArchivesAndKeysAreCleared {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id speedBefore = [defaults objectForKey:@"LWSpeedUp"];
    id muteBefore = [defaults objectForKey:@"LWAudioMuted"];

    // Create the manager BEFORE planting legacy keys: -init auto-migrates and
    // would otherwise consume the keys we are about to test.
    LWWQXArchiveManager *manager = [[LWWQXArchiveManager alloc] init];
    [defaults setBool:YES forKey:@"LWSpeedUp"];
    [defaults setBool:YES forKey:@"LWAudioMuted"];

    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"migration" directory:@"migration_dir"];
    // Inject without addArchive: so the injected set is exactly what migration sees.
    [manager setValue:[@{archive.name: archive} mutableCopy] forKey:@"archives"];

    BOOL changed = [manager migrateLegacyPreferencesIfNeeded];
    XCTAssertTrue(changed);
    XCTAssertTrue(archive.speedUp);
    XCTAssertTrue(archive.muted);
    XCTAssertNil([defaults objectForKey:@"LWSpeedUp"]);
    XCTAssertNil([defaults objectForKey:@"LWAudioMuted"]);
    XCTAssertFalse([manager migrateLegacyPreferencesIfNeeded], @"idempotent");

    [self restoreDefaults:defaults speed:speedBefore mute:muteBefore];
}

- (void)testMigrationDoesNotOverwriteExistingPerArchiveSetting {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id speedBefore = [defaults objectForKey:@"LWSpeedUp"];
    id muteBefore = [defaults objectForKey:@"LWAudioMuted"];

    LWWQXArchiveManager *manager = [[LWWQXArchiveManager alloc] init];
    [defaults setBool:NO forKey:@"LWSpeedUp"];
    [defaults setBool:NO forKey:@"LWAudioMuted"];

    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"migration2" directory:@"migration_dir2"];
    archive.speedUp = YES;
    archive.muted = YES;
    [manager setValue:[@{archive.name: archive} mutableCopy] forKey:@"archives"];

    [manager migrateLegacyPreferencesIfNeeded];
    XCTAssertTrue(archive.speedUp, @"existing per-archive ON must survive legacy OFF");
    XCTAssertTrue(archive.muted, @"existing per-archive ON must survive legacy OFF");

    [self restoreDefaults:defaults speed:speedBefore mute:muteBefore];
}

- (void)restoreDefaults:(NSUserDefaults *)defaults speed:(id)speed mute:(id)mute {
    if (speed) [defaults setObject:speed forKey:@"LWSpeedUp"];
    else [defaults removeObjectForKey:@"LWSpeedUp"];
    if (mute) [defaults setObject:mute forKey:@"LWAudioMuted"];
    else [defaults removeObjectForKey:@"LWAudioMuted"];
}

@end

//
//  LWArchiveSortSettingsTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWArchiveSortSettings.h"
#import "LWWQXArchive.h"

@interface LWArchiveSortSettingsTests : XCTestCase
@property (nonatomic, copy) NSString *suiteName;
@property (nonatomic, strong) NSUserDefaults *defaults;
@property (nonatomic, strong) LWArchiveSortSettings *settings;
@end

@implementation LWArchiveSortSettingsTests

- (void)setUp {
    [super setUp];
    self.suiteName = [NSString stringWithFormat:@"LWArchiveSortSettingsTests.%@", [NSUUID UUID].UUIDString];
    self.defaults = [[NSUserDefaults alloc] initWithSuiteName:self.suiteName];
    [self.defaults removePersistentDomainForName:self.suiteName];
    self.settings = [[LWArchiveSortSettings alloc] initWithDefaults:self.defaults];
}

- (void)tearDown {
    [self.defaults removePersistentDomainForName:self.suiteName];
    [super tearDown];
}

- (LWWQXArchive *)archiveNamed:(NSString *)name machine:(LWWQXMachineType)machine openedAt:(NSTimeInterval)ts {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:name directory:@"test_sort"];
    archive.machine = machine;
    if (ts > 0) archive.lastOpenedDate = [NSDate dateWithTimeIntervalSince1970:ts];
    return archive;
}

- (NSArray<NSString *> *)sortedNamesForArchives:(NSArray<LWWQXArchive *> *)list {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    for (LWWQXArchive *archive in list) {
        dict[archive.name] = archive;
    }
    return [self.settings sortedNamesFromArchives:dict];
}

- (void)testDefaultsAndInvalidStoredModeFallback {
    XCTAssertEqual(self.settings.mode, LWArchiveSortModeName);
    XCTAssertTrue(self.settings.ascending);

    [self.defaults setInteger:99 forKey:@"LWArchiveSortMode"];
    LWArchiveSortSettings *reloaded = [[LWArchiveSortSettings alloc] initWithDefaults:self.defaults];
    XCTAssertEqual(reloaded.mode, LWArchiveSortModeName);
    XCTAssertTrue(reloaded.ascending);
}

- (void)testMissingAscendingUsesModeNaturalDefault {
    // Only mode persisted (no ascending key): Recent must still default to
    // 最近优先 (NO), other modes to ascending (YES).
    [self.defaults setInteger:LWArchiveSortModeRecent forKey:@"LWArchiveSortMode"];
    LWArchiveSortSettings *recent = [[LWArchiveSortSettings alloc] initWithDefaults:self.defaults];
    XCTAssertEqual(recent.mode, LWArchiveSortModeRecent);
    XCTAssertFalse(recent.ascending);

    [self.defaults setInteger:LWArchiveSortModeMachine forKey:@"LWArchiveSortMode"];
    LWArchiveSortSettings *machine = [[LWArchiveSortSettings alloc] initWithDefaults:self.defaults];
    XCTAssertEqual(machine.mode, LWArchiveSortModeMachine);
    XCTAssertTrue(machine.ascending);
}

- (void)testModeSwitchAppliesNaturalDefaultDirectionAndPersists {
    [self.settings setMode:LWArchiveSortModeMachine];
    XCTAssertEqual(self.settings.mode, LWArchiveSortModeMachine);
    XCTAssertTrue(self.settings.ascending);

    // Turning machine sort descending must survive an ascending->descending flip.
    [self.settings setAscending:NO];
    LWArchiveSortSettings *reloaded = [[LWArchiveSortSettings alloc] initWithDefaults:self.defaults];
    XCTAssertEqual(reloaded.mode, LWArchiveSortModeMachine);
    XCTAssertFalse(reloaded.ascending);

    [reloaded setMode:LWArchiveSortModeRecent];
    XCTAssertFalse(reloaded.ascending, @"recent sort defaults to 最近优先");
    LWArchiveSortSettings *reloadedRecent = [[LWArchiveSortSettings alloc] initWithDefaults:self.defaults];
    XCTAssertEqual(reloadedRecent.mode, LWArchiveSortModeRecent);
    XCTAssertFalse(reloadedRecent.ascending);

    [reloadedRecent setAscending:YES];
    LWArchiveSortSettings *reloadedAscending = [[LWArchiveSortSettings alloc] initWithDefaults:self.defaults];
    XCTAssertTrue(reloadedAscending.ascending);
    XCTAssertEqual(reloadedAscending.mode, LWArchiveSortModeRecent);

    [reloadedAscending setMode:LWArchiveSortModeName];
    XCTAssertTrue(reloadedAscending.ascending, @"name sort defaults to ascending");

    // Re-selecting the current mode keeps a user-chosen non-default direction.
    [reloadedAscending setAscending:NO];
    [reloadedAscending setMode:LWArchiveSortModeName];
    XCTAssertFalse(reloadedAscending.ascending);
    LWArchiveSortSettings *reloadedKept = [[LWArchiveSortSettings alloc] initWithDefaults:self.defaults];
    XCTAssertEqual(reloadedKept.mode, LWArchiveSortModeName);
    XCTAssertFalse(reloadedKept.ascending);

    [reloadedKept setMode:(LWArchiveSortMode)12345];
    XCTAssertEqual(reloadedKept.mode, LWArchiveSortModeName);
}

- (void)testChangeNotificationFiresSynchronouslyOnMainThread {
    __block NSInteger notifications = 0;
    id token = [NSNotificationCenter.defaultCenter addObserverForName:LWArchiveSortSettingsDidChangeNotification
                                                               object:self.settings
                                                                queue:nil
                                                           usingBlock:^(NSNotification * _Nonnull note) {
        if ([NSThread isMainThread]) notifications++;
    }];
    [self.settings setMode:LWArchiveSortModeRecent];
    XCTAssertEqual(notifications, 1);
    [self.settings setAscending:YES];
    XCTAssertEqual(notifications, 2);
    // Setting identical values is a no-op and should not spam observers.
    [self.settings setAscending:YES];
    XCTAssertEqual(notifications, 2);
    [NSNotificationCenter.defaultCenter removeObserver:token];
}

- (void)testNameSortUsesNaturalNumericOrderingInBothDirections {
    NSArray *list = @[
        [self archiveNamed:@"item10" machine:LWWQXMachineTypeNC1020 openedAt:0],
        [self archiveNamed:@"item2" machine:LWWQXMachineTypeNC1020 openedAt:0],
        [self archiveNamed:@"item1" machine:LWWQXMachineTypeNC1020 openedAt:0],
    ];
    [self.settings setMode:LWArchiveSortModeName];
    XCTAssertEqualObjects([self sortedNamesForArchives:list], (@[@"item1", @"item2", @"item10"]));

    [self.settings setAscending:NO];
    XCTAssertEqualObjects([self sortedNamesForArchives:list], (@[@"item10", @"item2", @"item1"]));
}

- (void)testMachineSortGroupsByModelAndTiebreaksByName {
    NSArray *list = @[
        [self archiveNamed:@"b2" machine:LWWQXMachineTypeBK4980 openedAt:0],
        [self archiveNamed:@"n3000b" machine:LWWQXMachineTypeNC3000 openedAt:0],
        [self archiveNamed:@"n1020b" machine:LWWQXMachineTypeNC1020 openedAt:0],
        [self archiveNamed:@"n1020a" machine:LWWQXMachineTypeNC1020 openedAt:0],
        [self archiveNamed:@"n3000a" machine:LWWQXMachineTypeNC3000 openedAt:0],
        [self archiveNamed:@"a4980" machine:LWWQXMachineTypeBK4980 openedAt:0],
    ];
    [self.settings setMode:LWArchiveSortModeMachine];
    XCTAssertEqualObjects([self sortedNamesForArchives:list],
                          (@[@"n1020a", @"n1020b", @"n3000a", @"n3000b", @"a4980", @"b2"]));

    [self.settings setAscending:NO];
    XCTAssertEqualObjects([self sortedNamesForArchives:list],
                          (@[@"a4980", @"b2", @"n3000a", @"n3000b", @"n1020a", @"n1020b"]),
                          @"descending machine order reverses groups but keeps names ascending inside");
}

- (void)testRecentSortPutsNeverOpenedAtBottomAndOrdersByDate {
    NSArray *list = @[
        [self archiveNamed:@"never_b" machine:LWWQXMachineTypeNC1020 openedAt:0],
        [self archiveNamed:@"middle" machine:LWWQXMachineTypeNC1020 openedAt:200],
        [self archiveNamed:@"never_a" machine:LWWQXMachineTypeNC1020 openedAt:0],
        [self archiveNamed:@"oldest" machine:LWWQXMachineTypeNC1020 openedAt:100],
        [self archiveNamed:@"newest" machine:LWWQXMachineTypeNC1020 openedAt:300],
    ];
    [self.settings setMode:LWArchiveSortModeRecent];
    XCTAssertEqualObjects([self sortedNamesForArchives:list],
                          (@[@"newest", @"middle", @"oldest", @"never_a", @"never_b"]));

    [self.settings setAscending:YES];
    XCTAssertEqualObjects([self sortedNamesForArchives:list],
                          (@[@"oldest", @"middle", @"newest", @"never_a", @"never_b"]),
                          @"最早优先 still keeps never-opened entries at the bottom");
}

- (void)testEmptyAndUnnamedFieldsAreHandledSafely {
    XCTAssertEqualObjects([self.settings sortedNamesFromArchives:@{}], @[]);
    // A freshly initialized archive has no name yet; compareArchive: must not crash.
    LWWQXArchive *unnamed = [[LWWQXArchive alloc] init];
    LWWQXArchive *named = [[LWWQXArchive alloc] initWithName:@"a" directory:@"d"];
    // nil sorts before named ascending.
    XCTAssertEqual([self.settings compareArchive:unnamed withArchive:named], NSOrderedAscending);
    XCTAssertEqual([self.settings compareArchive:named withArchive:unnamed], NSOrderedDescending);
}

- (void)testDirectionAndModeTitles {
    XCTAssertEqualObjects([LWArchiveSortSettings titleForMode:LWArchiveSortModeName], @"名称");
    XCTAssertEqualObjects([LWArchiveSortSettings titleForMode:LWArchiveSortModeMachine], @"机型");
    XCTAssertEqualObjects([LWArchiveSortSettings titleForMode:LWArchiveSortModeRecent], @"最近使用");
    XCTAssertEqualObjects([LWArchiveSortSettings titleForAscending:YES mode:LWArchiveSortModeName], @"升序");
    XCTAssertEqualObjects([LWArchiveSortSettings titleForAscending:NO mode:LWArchiveSortModeName], @"降序");
    XCTAssertEqualObjects([LWArchiveSortSettings titleForAscending:YES mode:LWArchiveSortModeRecent], @"最早优先");
    XCTAssertEqualObjects([LWArchiveSortSettings titleForAscending:NO mode:LWArchiveSortModeRecent], @"最近优先");
}

@end

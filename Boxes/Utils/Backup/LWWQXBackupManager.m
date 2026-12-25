//
//  LWWQXBackupManager.m
//  Boxes
//

#import "LWWQXBackupManager.h"
#import "LWWQXArchiveManager.h"
#import "LWWQXRomPool.h"
#import "LWFileTools.h"

NSNotificationName const LWWQXArchiveBackupDidRestoreNotification = @"LWWQXArchiveBackupDidRestoreNotification";

static NSString * const LWWQXBackupErrorDomain = @"LWWQXBackupManager";

static NSError *LWEBackupError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:LWWQXBackupErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}

#pragma mark - Little-endian helpers

static void LWAppendU16(NSMutableData *data, uint16_t value) {
    uint8_t bytes[2] = {(uint8_t)(value & 0xff), (uint8_t)(value >> 8)};
    [data appendBytes:bytes length:2];
}

static void LWAppendU32(NSMutableData *data, uint32_t value) {
    uint8_t bytes[4] = {(uint8_t)(value & 0xff), (uint8_t)((value >> 8) & 0xff),
                        (uint8_t)((value >> 16) & 0xff), (uint8_t)(value >> 24)};
    [data appendBytes:bytes length:4];
}

static BOOL LWHasRange(NSData *data, NSUInteger offset, NSUInteger length) {
    return offset <= data.length && length <= data.length - offset;
}

static uint16_t LWReadU16(NSData *data, NSUInteger offset) {
    if (!LWHasRange(data, offset, 2)) return 0;
    const uint8_t *p = (const uint8_t *)data.bytes + offset;
    return (uint16_t)(p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t LWReadU32(NSData *data, NSUInteger offset) {
    if (!LWHasRange(data, offset, 4)) return 0;
    const uint8_t *p = (const uint8_t *)data.bytes + offset;
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

#pragma mark - CRC32

static uint32_t LWCRC32(const uint8_t *bytes, NSUInteger length) {
    static uint32_t table[256];
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        for (uint32_t i = 0; i < 256; ++i) {
            uint32_t c = i;
            for (int k = 0; k < 8; ++k) c = (c & 1) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
            table[i] = c;
        }
    });
    uint32_t crc = 0xFFFFFFFFu;
    for (NSUInteger i = 0; i < length; ++i) {
        crc = table[(crc ^ bytes[i]) & 0xff] ^ (crc >> 8);
    }
    return crc ^ 0xFFFFFFFFu;
}

#pragma mark - File helpers

static BOOL LWIsSafeRelativePath(NSString *path) {
    if (!path.length || [path hasPrefix:@"/"] || [path containsString:@".."] ||
        [path rangeOfString:@":"].location != NSNotFound) {
        return NO;
    }
    for (NSString *component in path.pathComponents) {
        if (!component.length || [component isEqualToString:@".."]) return NO;
    }
    return YES;
}

// Atomic snapshot/flash writes stage to <path>.tmp before rename, where <path>
// is a snapshot or writable-flash file (.sts, .nor, .flash, .fls, .state).
// Matching that pattern avoids dropping a user-imported ROM whose filename
// merely happens to end in .tmp.
static BOOL LWIsAtomicWriteTempFile(NSString *fileName) {
    if (![fileName hasSuffix:@".tmp"]) return NO;
    NSString *baseName = [fileName substringToIndex:fileName.length - 4];
    NSString *ext = baseName.pathExtension.lowercaseString;
    return [ext isEqualToString:@"sts"] || [ext isEqualToString:@"nor"] ||
           [ext isEqualToString:@"flash"] || [ext isEqualToString:@"fls"] ||
           [ext isEqualToString:@"state"];
}

static NSArray<NSString *> *LWRelativeFilesInDirectory(NSURL *directory) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *error = nil;
    NSArray<NSString *> *subpaths = [fm subpathsOfDirectoryAtPath:directory.path error:&error];
    if (!subpaths) return @[];
    NSMutableArray<NSString *> *files = [NSMutableArray array];
    for (NSString *relative in subpaths) {
        if (!LWIsSafeRelativePath(relative)) continue;
        // Filter hidden components anywhere in the relative path (.DS_Store)
        // and interrupted atomic-write temporaries, except ROM-pool
        // slot sidecars (rom_pool/.<hash>.slot) so a restored orphan 4980
        // 8.BIN/E.BIN keeps its model attribution.
        NSArray<NSString *> *components = relative.pathComponents;
        BOOL isPoolSidecar = components.count == 2 &&
            [components[0] isEqualToString:[LWWQXRomPool poolDirectoryName]] &&
            [components[1] hasPrefix:@"."] && [components[1] hasSuffix:@".slot"];
        if (!isPoolSidecar) {
            if (LWIsAtomicWriteTempFile(components.lastObject)) continue;  // interrupted atomic writes
            BOOL hasHiddenComponent = NO;
            for (NSString *component in components) {
                if ([component hasPrefix:@"."]) {
                    hasHiddenComponent = YES;
                    break;
                }
            }
            if (hasHiddenComponent) continue;
        }
        NSString *absolute = [directory.path stringByAppendingPathComponent:relative];
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:absolute isDirectory:&isDirectory] || isDirectory) continue;
        [files addObject:relative];
    }
    return [files sortedArrayUsingSelector:@selector(compare:)];
}

#pragma mark - ZIP writing (stored / method 0)

static void LWAppendLocalHeader(NSMutableData *zip, NSData *name, uint32_t crc, uint32_t size) {
    LWAppendU32(zip, 0x04034b50);
    LWAppendU16(zip, 20);   // version needed
    LWAppendU16(zip, 0x0800); // flags: bit 11 = UTF-8 file name
    LWAppendU16(zip, 0);    // stored
    LWAppendU16(zip, 0);    // DOS time
    LWAppendU16(zip, 0x21); // DOS date 1980-01-01
    LWAppendU32(zip, crc);
    LWAppendU32(zip, size); // compressed
    LWAppendU32(zip, size); // uncompressed
    LWAppendU16(zip, (uint16_t)name.length);
    LWAppendU16(zip, 0);    // extra length
}

static void LWAppendCentralHeader(NSMutableData *zip, NSData *name, uint32_t crc,
                                  uint32_t size, uint32_t localOffset) {
    LWAppendU32(zip, 0x02014b50);
    LWAppendU16(zip, 20);   // version made by
    LWAppendU16(zip, 20);   // version needed
    LWAppendU16(zip, 0x0800); // flags: bit 11 = UTF-8 file name
    LWAppendU16(zip, 0);    // stored
    LWAppendU16(zip, 0);
    LWAppendU16(zip, 0x21);
    LWAppendU32(zip, crc);
    LWAppendU32(zip, size);
    LWAppendU32(zip, size);
    LWAppendU16(zip, (uint16_t)name.length);
    LWAppendU16(zip, 0);    // extra
    LWAppendU16(zip, 0);    // comment
    LWAppendU16(zip, 0);    // disk
    LWAppendU16(zip, 0);    // internal attrs
    LWAppendU32(zip, 0);    // external attrs
    LWAppendU32(zip, localOffset);
}

#pragma mark - LWWQXBackupManager

@implementation LWWQXBackupManager

+ (NSURL *)suggestedBackupURL {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyyMMdd-HHmm";
    NSString *name = [NSString stringWithFormat:@"电子盒子备份-%@.zip", [formatter stringFromDate:NSDate.date]];
    return [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
}

+ (BOOL)createBackupToURL:(NSURL *)url error:(NSError **)error {
    return [self createZipAtURL:url
                  fromDirectory:[NSURL fileURLWithPath:[LWFileTools documentDirectoryPath]]
                          error:error];
}

+ (BOOL)createZipAtURL:(NSURL *)zipURL fromDirectory:(NSURL *)directory error:(NSError **)error {
    NSArray<NSString *> *files = LWRelativeFilesInDirectory(directory);
    NSMutableData *zip = [NSMutableData data];
    NSMutableArray<NSDictionary *> *central = [NSMutableArray array];

    for (NSString *relative in files) {
        NSString *absolute = [directory.path stringByAppendingPathComponent:relative];
        NSData *data = [NSData dataWithContentsOfFile:absolute
                                              options:NSDataReadingMappedIfSafe
                                                error:error];
        if (!data) return NO;
        NSData *name = [relative dataUsingEncoding:NSUTF8StringEncoding];
        if (name.length > UINT16_MAX || data.length > UINT32_MAX) {
            if (error) *error = LWEBackupError(2, @"文件过大，无法写入备份");
            return NO;
        }
        uint32_t crc = LWCRC32(data.bytes, data.length);
        uint32_t offset = (uint32_t)zip.length;
        LWAppendLocalHeader(zip, name, crc, (uint32_t)data.length);
        [zip appendData:name];
        [zip appendData:data];
        [central addObject:@{@"name": name, @"crc": @(crc), @"size": @(data.length), @"offset": @(offset)}];
    }

    uint32_t centralOffset = (uint32_t)zip.length;
    for (NSDictionary *entry in central) {
        NSData *name = entry[@"name"];
        LWAppendCentralHeader(zip, name, [entry[@"crc"] unsignedIntValue],
                              [entry[@"size"] unsignedIntValue],
                              [entry[@"offset"] unsignedIntValue]);
        [zip appendData:name];
    }
    uint32_t centralSize = (uint32_t)zip.length - centralOffset;

    LWAppendU32(zip, 0x06054b50);
    LWAppendU16(zip, 0);
    LWAppendU16(zip, 0);
    LWAppendU16(zip, (uint16_t)central.count);
    LWAppendU16(zip, (uint16_t)central.count);
    LWAppendU32(zip, centralSize);
    LWAppendU32(zip, centralOffset);
    LWAppendU16(zip, 0);

    return [zip writeToURL:zipURL options:NSDataWritingAtomic error:error];
}

+ (BOOL)extractZipAtURL:(NSURL *)zipURL toDirectory:(NSURL *)directory error:(NSError **)error {
    NSError *readError = nil;
    NSData *zip = [NSData dataWithContentsOfURL:zipURL options:NSDataReadingMappedIfSafe error:&readError];
    if (!zip) {
        if (error) *error = readError;
        return NO;
    }

    NSUInteger eocd = NSNotFound;
    NSUInteger lowerBound = zip.length > 65557 ? zip.length - 65557 : 0;
    if (zip.length >= 22) {
        for (NSInteger offset = (NSInteger)zip.length - 22; offset >= (NSInteger)lowerBound; --offset) {
            if (LWReadU32(zip, (NSUInteger)offset) == 0x06054b50) {
                eocd = (NSUInteger)offset;
                break;
            }
        }
    }
    if (eocd == NSNotFound || !LWHasRange(zip, eocd, 22)) {
        if (error) *error = LWEBackupError(3, @"不是有效的备份 zip");
        return NO;
    }

    uint16_t entryCount = LWReadU16(zip, eocd + 10);
    uint32_t centralOffset = LWReadU32(zip, eocd + 16);
    uint32_t centralSize = LWReadU32(zip, eocd + 12);
    if ((uint64_t)centralOffset + centralSize > eocd) {
        if (error) *error = LWEBackupError(4, @"备份目录损坏");
        return NO;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:directory.path withIntermediateDirectories:YES attributes:nil error:nil];

    NSUInteger cursor = centralOffset;
    for (uint16_t i = 0; i < entryCount; ++i) {
        if (!LWHasRange(zip, cursor, 46) || LWReadU32(zip, cursor) != 0x02014b50) {
            if (error) *error = LWEBackupError(5, @"备份条目损坏");
            return NO;
        }
        uint16_t method = LWReadU16(zip, cursor + 10);
        uint32_t crc = LWReadU32(zip, cursor + 16);
        uint32_t compressedSize = LWReadU32(zip, cursor + 20);
        uint32_t uncompressedSize = LWReadU32(zip, cursor + 24);
        uint16_t nameLength = LWReadU16(zip, cursor + 28);
        uint16_t extraLength = LWReadU16(zip, cursor + 30);
        uint16_t commentLength = LWReadU16(zip, cursor + 32);
        uint32_t localOffset = LWReadU32(zip, cursor + 42);
        if (!LWHasRange(zip, cursor + 46, nameLength)) {
            if (error) *error = LWEBackupError(6, @"备份文件名损坏");
            return NO;
        }
        NSData *nameData = [zip subdataWithRange:NSMakeRange(cursor + 46, nameLength)];
        NSString *relative = [[NSString alloc] initWithData:nameData encoding:NSUTF8StringEncoding];
        if (!LWIsSafeRelativePath(relative)) {
            if (error) *error = LWEBackupError(7, @"备份包含非法路径");
            return NO;
        }

        if (!LWHasRange(zip, localOffset, 30) || LWReadU32(zip, localOffset) != 0x04034b50) {
            if (error) *error = LWEBackupError(8, @"备份数据头损坏");
            return NO;
        }
        uint16_t localNameLength = LWReadU16(zip, localOffset + 26);
        uint16_t localExtraLength = LWReadU16(zip, localOffset + 28);
        NSUInteger dataOffset = localOffset + 30 + localNameLength + localExtraLength;
        if (method != 0 || compressedSize != uncompressedSize ||
            !LWHasRange(zip, dataOffset, compressedSize)) {
            if (error) *error = LWEBackupError(9, @"不支持的备份格式或截断文件");
            return NO;
        }
        NSData *fileData = [zip subdataWithRange:NSMakeRange(dataOffset, compressedSize)];
        if (LWCRC32(fileData.bytes, fileData.length) != crc) {
            if (error) *error = LWEBackupError(10, [NSString stringWithFormat:@"校验失败：%@", relative]);
            return NO;
        }

        NSString *destination = [directory.path stringByAppendingPathComponent:relative];
        [fm createDirectoryAtPath:destination.stringByDeletingLastPathComponent
   withIntermediateDirectories:YES attributes:nil error:nil];
        if (![fileData writeToFile:destination options:NSDataWritingAtomic error:error]) return NO;

        cursor += 46 + nameLength + extraLength + commentLength;
    }

    NSString *configPath = [directory.path stringByAppendingPathComponent:@"config.json"];
    NSData *configData = [NSData dataWithContentsOfFile:configPath];
    id config = configData ? [NSJSONSerialization JSONObjectWithData:configData options:0 error:nil] : nil;
    if (![config isKindOfClass:[NSDictionary class]]) {
        if (error) *error = LWEBackupError(11, @"备份中缺少有效的 config.json");
        return NO;
    }
    return YES;
}

+ (BOOL)restoreBackupFromURL:(NSURL *)url error:(NSError **)error {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *staging = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"bx_restore_%@", [NSUUID UUID].UUIDString]];
    NSURL *stagingURL = [NSURL fileURLWithPath:staging];
    BOOL ok = [self extractZipAtURL:url toDirectory:stagingURL error:error];
    if (!ok) {
        [fm removeItemAtPath:staging error:nil];
        return NO;
    }

    NSString *documents = [LWFileTools documentDirectoryPath];
    for (NSString *relative in LWRelativeFilesInDirectory(stagingURL)) {
        NSString *source = [staging stringByAppendingPathComponent:relative];
        NSString *destination = [documents stringByAppendingPathComponent:relative];
        [fm createDirectoryAtPath:destination.stringByDeletingLastPathComponent
   withIntermediateDirectories:YES attributes:nil error:nil];
        if ([fm fileExistsAtPath:destination] && ![fm removeItemAtPath:destination error:error]) {
            [fm removeItemAtPath:staging error:nil];
            return NO;
        }
        if (![fm copyItemAtPath:source toPath:destination error:error]) {
            [fm removeItemAtPath:staging error:nil];
            return NO;
        }
    }
    [fm removeItemAtPath:staging error:nil];

    dispatch_async(dispatch_get_main_queue(), ^{
        [LWWQXArchiveManager.sharedInstance reloadFromDisk];
        [NSNotificationCenter.defaultCenter postNotificationName:LWWQXArchiveBackupDidRestoreNotification
                                                          object:self];
    });
    return YES;
}

@end

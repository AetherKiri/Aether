// clang++ -std=c++17 -fobjc-arc -framework Foundation tests/unity_runtime/apple_import_cache.mm -o /tmp/ios-import-cache
#include "../../bridge/unity_runtime/apple_import_cache.h"
#include <cassert>
#include <sys/clonefile.h>

int main() {
    @autoreleasepool {
        NSMutableDictionary *pack = [@{@"version": @"2022.3.26f1", @"backend": @"il2cpp",
            @"defaults": @"textures", @"interpreter": @"vm1"} mutableCopy];
        NSString *key = UnityIOSImportPackID(@"base", pack, @"stamp");
        pack[@"interpreter"] = @"vm2";
        assert([key isEqual:UnityIOSImportPackID(@"base", pack, @"stamp")]);
        assert(![key isEqual:UnityIOSImportPackID(@"different-sdk-and-importer", pack, @"stamp")]);
        assert(![key isEqual:UnityIOSImportPackID(@"base", pack, @"updated")]);
        for (NSString *field in @[@"version", @"defaults"]) {
            NSMutableDictionary *changed = [pack mutableCopy];
            changed[field] = @"changed";
            assert(![key isEqual:UnityIOSImportPackID(@"base", changed, @"stamp")]);
        }
        pack[@"backend"] = @"mono-interpreter";
        assert([UnityIOSImportPackID(@"base", pack, @"stamp") isEqual:@"base/mobile-textures-2/vm2/textures/stamp"]);
        pack[@"interpreter"] = @"vm3";
        assert([UnityIOSImportPackID(@"base", pack, nil) isEqual:@"base/mobile-textures-2/vm3/textures/"]);

        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *bank = [base stringByAppendingPathComponent:@"unity"];
        NSString *save = [base stringByAppendingPathComponent:@"slot"];
        auto importName = ^NSString *(NSString *digit) {
            return [@"import-" stringByAppendingString:[@"" stringByPaddingToLength:64 withString:digit startingAtIndex:0]];
        };
        auto create = ^NSString *(NSString *digit) {
            NSString *dir = [bank stringByAppendingPathComponent:importName(digit)];
            assert([fm createDirectoryAtPath:[dir stringByAppendingPathComponent:@"Data"] withIntermediateDirectories:YES attributes:nil error:nil]);
            assert([@"{}" writeToFile:[dir stringByAppendingPathComponent:@"complete.json"] atomically:YES encoding:NSUTF8StringEncoding error:nil]);
            assert([@"test" writeToFile:[dir stringByAppendingPathComponent:@"Data/globalgamemanagers"] atomically:YES encoding:NSUTF8StringEncoding error:nil]);
            return dir;
        };
        NSString *current = create(@"a"), *obsolete = create(@"b"), *older = create(@"c");
        NSString *other = create(@"d"), *unknown = create(@"z"), *incomplete = create(@"1");
        assert([fm createDirectoryAtPath:[older stringByAppendingPathComponent:@"SaveData"] withIntermediateDirectories:NO attributes:nil error:nil]);
        assert([fm removeItemAtPath:[incomplete stringByAppendingPathComponent:@"complete.json"] error:nil]);
        assert([@"keep" writeToFile:[other stringByAppendingPathComponent:@"settings"] atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        assert([@"progress" writeToFile:save atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        assert([fm createSymbolicLinkAtPath:[obsolete stringByAppendingPathComponent:@"SaveData"] withDestinationPath:save error:nil]);
        assert([@"runtime" writeToFile:[obsolete stringByAppendingPathComponent:@"mono_crash.mem.100.1.blob"] atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        // A failed IL2CPP session writes a diagnostic beside the converted data.
        NSString *failed = create(@"7"), *linkedError = create(@"8"), *errorDir = create(@"9");
        NSString *unidentified = create(@"0");
        auto writeMetadata = ^(NSString *dir) {
            NSString *metadata = [dir stringByAppendingPathComponent:@"Data/Managed/Metadata"];
            assert([fm createDirectoryAtPath:metadata withIntermediateDirectories:YES attributes:nil error:nil]);
            assert([@"test" writeToFile:[metadata stringByAppendingPathComponent:@"global-metadata.dat"]
                atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        };
        for (NSString *dir in @[failed, current, older, other, linkedError, errorDir]) writeMetadata(dir);
        for (NSString *dir in @[failed, current, older, other, unidentified]) {
            assert([@"runtime failure\n" writeToFile:[dir stringByAppendingPathComponent:@"script.error"]
                atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        }
        assert([fm createSymbolicLinkAtPath:[failed stringByAppendingPathComponent:@"SaveData"] withDestinationPath:save error:nil]);
        assert([fm createSymbolicLinkAtPath:[linkedError stringByAppendingPathComponent:@"script.error"] withDestinationPath:save error:nil]);
        assert([fm createDirectoryAtPath:[errorDir stringByAppendingPathComponent:@"script.error"] withIntermediateDirectories:NO attributes:nil error:nil]);
        NSString *linked = [bank stringByAppendingPathComponent:importName(@"e")];
        assert([fm createSymbolicLinkAtPath:linked withDestinationPath:current error:nil]);
        NSString *nested = create(@"2");
        assert([fm createDirectoryAtPath:[nested stringByAppendingPathComponent:@"Data/Saves"] withIntermediateDirectories:NO attributes:nil error:nil]);
        // A killed ASTC import leaves a partial output next to the original
        // stream. A prefix, a broken staging tree or a symlink is not proof.
        auto staging = ^NSString *(NSString *kind) {
            NSString *name = [@"preparing-" stringByAppendingString:
                [kind isEqual:@"unknown"] ? @"other" : NSUUID.UUID.UUIDString];
            NSString *dir = [bank stringByAppendingPathComponent:name];
            NSString *data = [dir stringByAppendingPathComponent:@"Data"];
            assert([fm createDirectoryAtPath:data withIntermediateDirectories:YES attributes:nil error:nil]);
            auto touch = ^(NSString *path) {
                assert([@"test" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]);
            };
            touch([data stringByAppendingPathComponent:@"globalgamemanagers"]);
            NSString *source = [data stringByAppendingPathComponent:@"sharedassets0.assets.resS"];
            NSString *partial = [source stringByAppendingPathExtension:@"aether-astc"];
            if (![kind isEqual:@"missing"]) touch(source);
            if ([kind isEqual:@"link"]) assert([fm createSymbolicLinkAtPath:partial withDestinationPath:save error:nil]);
            else if (![kind isEqual:@"no-partial"]) touch(partial);
            if ([kind isEqual:@"save"]) touch([data stringByAppendingPathComponent:@"savedata"]);
            if ([kind isEqual:@"interrupted"]) touch([dir stringByAppendingPathComponent:@"display.json"]);
            if ([kind isEqual:@"extra"]) touch([dir stringByAppendingPathComponent:@"progress"]);
            return dir;
        };
        NSString *interrupted = staging(@"interrupted");
        NSArray *keep = @[staging(@"unknown"), staging(@"missing"), staging(@"link"), staging(@"no-partial"),
                          staging(@"save"), staging(@"extra")];
        RemoveObsoleteUnityImports(bank, incomplete.lastPathComponent);
        assert([fm fileExistsAtPath:interrupted]);
        assert([fm fileExistsAtPath:obsolete] && [fm fileExistsAtPath:failed]);
        assert([@"[]" writeToFile:[incomplete stringByAppendingPathComponent:@"complete.json"]
            atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        RemoveObsoleteUnityImports(bank, incomplete.lastPathComponent);
        assert([fm fileExistsAtPath:obsolete] && [fm fileExistsAtPath:failed]);
        RemoveObsoleteUnityImports(bank, current.lastPathComponent);
        assert(![fm fileExistsAtPath:obsolete] && ![fm fileExistsAtPath:failed]);
        assert(![fm fileExistsAtPath:interrupted]);
        for (NSString *dir in keep) assert([fm fileExistsAtPath:dir]);
        for (NSString *path in @[current, older, other, unknown, linked, incomplete, nested, linkedError, errorDir, unidentified, save])
            assert([fm fileExistsAtPath:path]);
        assert([[NSString stringWithContentsOfFile:save encoding:NSUTF8StringEncoding error:nil] isEqual:@"progress"]);
        auto makeMac = ^NSString *(NSString *digit) {
            NSString *dir = create(digit);
            writeMetadata(dir);
            NSString *app = [dir stringByAppendingPathComponent:@"Player.app"];
            NSString *resources = [app stringByAppendingPathComponent:@"Contents/Resources"];
            assert([fm createDirectoryAtPath:resources withIntermediateDirectories:YES attributes:nil error:nil]);
            assert([fm moveItemAtPath:[dir stringByAppendingPathComponent:@"Data"]
                               toPath:[resources stringByAppendingPathComponent:@"Data"] error:nil]);
            return app;
        };
        NSString *mac = makeMac(@"3"), *running = makeMac(@"4"), *dead = makeMac(@"5"), *real = makeMac(@"6");
        assert([fm createSymbolicLinkAtPath:[dead stringByAppendingPathComponent:@"SaveData"] withDestinationPath:save error:nil]);
        assert([fm createDirectoryAtPath:[real stringByAppendingPathComponent:@"SaveData"] withIntermediateDirectories:NO attributes:nil error:nil]);
        NSString *macError = makeMac(@"f");
        assert([@"keep" writeToFile:[macError.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"script.error"]
            atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        NSString *preparingMac = staging(@"in-use");
        RemoveObsoleteUnityImports(bank, importName(@"3"), [NSSet setWithObject:running.stringByResolvingSymlinksInPath]);
        assert(![fm fileExistsAtPath:dead]);
        assert([fm fileExistsAtPath:preparingMac]);
        for (NSString *path in @[mac, running, real, macError, save, current]) assert([fm fileExistsAtPath:path]);
        NSString *original = [base stringByAppendingPathComponent:@"original"];
        NSString *copy = [base stringByAppendingPathComponent:@"clone"];
        assert([[NSMutableData dataWithLength:1<<20] writeToFile:original atomically:NO]);
        if (clonefile(original.fileSystemRepresentation, copy.fileSystemRepresentation, 0) == 0) {
            int64_t initial = UnityPrivateFileBytes(copy.fileSystemRepresentation);
            if (initial >= 0) {
                assert(initial < (1 << 20));
                NSFileHandle *out = [NSFileHandle fileHandleForWritingAtPath:copy];
                [out writeData:[@"change" dataUsingEncoding:NSUTF8StringEncoding]];
                [out closeFile];
                assert(UnityPrivateFileBytes(copy.fileSystemRepresentation) > initial);
            }
        }
        assert([fm removeItemAtPath:base error:nil]);
        assert(UnityPrivateFileBytes(original.fileSystemRepresentation) < 0);
    }
}

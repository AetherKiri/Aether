#pragma once

#import <Foundation/Foundation.h>
#include <sys/attr.h>
#include <unistd.h>

// IL2CPP runs in the interpreter after import. Rebuilding that executable
// leaves converted assets unchanged. Keep the resolved SDK revision in the
// key because different source versions can share a target player.
static inline NSString *UnityIOSImportPackID(NSString *base, NSDictionary *player, NSString *stamp) {
    NSString *binding = player[@"interpreter"];
    if ([player[@"backend"] isEqual:@"il2cpp"]) {
        base = [@"il2cpp-ios/3/" stringByAppendingString:base];
        binding = player[@"version"];
    }
    return [base stringByAppendingFormat:@"/mobile-textures-2/%@/%@/%@", binding, player[@"defaults"], stamp ?: @""];
}

// File length includes the original game's entire APFS clone. Only extents
// exclusive to this file are reclaimed when the user clears the cache.
static int64_t UnityPrivateFileBytes(const char *path) {
    struct attrlist attrs = {};
    attrs.bitmapcount = ATTR_BIT_MAP_COUNT;
    attrs.commonattr = ATTR_CMN_RETURNED_ATTRS;
    attrs.forkattr = ATTR_CMNEXT_PRIVATESIZE;
    struct {
        uint32_t length;
        attribute_set_t returned;
        int64_t bytes;
    } result = {};
    if (getattrlist(path, &attrs, &result, sizeof(result), FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)
        || result.length < sizeof(result) || !(result.returned.forkattr & ATTR_CMNEXT_PRIVATESIZE))
        return -1;
    return result.bytes;
}

// Retire old imports only after validating the replacement. Older games
// can have real save directories beside Data. Keep those, invalid entries,
// other engines, and any directory the player is still using.
static void RemoveObsoleteUnityImports(NSString *cache, NSString *current, NSSet<NSString *> *macPlayers = nil) {
    NSFileManager *fm = NSFileManager.defaultManager;
    auto type = ^NSString *(NSString *path) {
        return [fm attributesOfItemAtPath:path error:nil][NSFileType];
    };
    if (![type(cache) isEqual:NSFileTypeDirectory]) return;
    NSCharacterSet *invalid = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet;
    auto isKey = ^BOOL(NSString *name) {
        return name.length == 71 && [name hasPrefix:@"import-"] &&
               [[name substringFromIndex:7] rangeOfCharacterFromSet:invalid].location == NSNotFound;
    };
    if (!isKey(current)) return;
    auto complete = ^BOOL(NSString *root) {
        NSString *marker = [root stringByAppendingPathComponent:@"complete.json"];
        NSDictionary *attributes = [fm attributesOfItemAtPath:marker error:nil];
        return [attributes[NSFileType] isEqual:NSFileTypeRegular] && [attributes[NSFileSize] integerValue] == 2 &&
            [[NSString stringWithContentsOfFile:marker encoding:NSUTF8StringEncoding error:nil] isEqual:@"{}"];
    };
    NSString *active = [cache stringByAppendingPathComponent:current];
    NSString *dataPath = macPlayers ? @"Player.app/Contents/Resources/Data" : @"Data";
    if (![type(active) isEqual:NSFileTypeDirectory] ||
        !complete(active) ||
        ![type([[active stringByAppendingPathComponent:dataPath] stringByAppendingPathComponent:@"globalgamemanagers"]) isEqual:NSFileTypeRegular]) return;
    for (NSString *name in [fm contentsOfDirectoryAtPath:cache error:nil]) {
        if ([name isEqual:current]) continue;
        // The iOS import queue is serial and no player uses staging paths.
        // A forced exit during encoding can strand a full copy of Data.
        // On macOS another process could still be preparing a player.
        const BOOL staging = !macPlayers && [name hasPrefix:@"preparing-"];
        if (staging) {
            NSString *suffix = [name substringFromIndex:@"preparing-".length];
            NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:suffix];
            if (![uuid.UUIDString isEqual:suffix]) continue;
        } else if (!isKey(name)) continue;
        NSString *root = [cache stringByAppendingPathComponent:name];
        if (![type(root) isEqual:NSFileTypeDirectory]) continue;
        if (!staging && !complete(root)) continue;
        if (macPlayers) {
            NSString *player = [root stringByAppendingPathComponent:@"Player.app"];
            if (![type(player) isEqual:NSFileTypeDirectory] ||
                [macPlayers containsObject:player.stringByResolvingSymlinksInPath]) continue;
            NSString *saves = [player stringByAppendingPathComponent:@"SaveData"];
            if (type(saves) && ![type(saves) isEqual:NSFileTypeSymbolicLink]) continue;
            NSArray *files = [fm contentsOfDirectoryAtPath:player error:nil];
            if (!files || ![[NSSet setWithArray:files] isSubsetOfSet:[NSSet setWithArray:@[@"Contents", @"SaveData"]]]) continue;
        }
        NSString *data = [root stringByAppendingPathComponent:dataPath];
        if (![type(data) isEqual:NSFileTypeDirectory] ||
            ![type([data stringByAppendingPathComponent:@"globalgamemanagers"]) isEqual:NSFileTypeRegular]) continue;
        if (type([data stringByAppendingPathComponent:@"SaveData"]) ||
            type([data stringByAppendingPathComponent:@"Saves"])) continue;
        NSArray *entries = [fm contentsOfDirectoryAtPath:root error:nil];
        if (staging) {
            // A UUID alone is insufficient. Require the importer's unfinished
            // output alongside its source in a never-published directory.
            if (![entries containsObject:@"Data"]) continue;
            if (entries.count != 1 &&
                !(entries.count == 2 && [entries containsObject:@"display.json"] &&
                  [type([root stringByAppendingPathComponent:@"display.json"]) isEqual:NSFileTypeRegular])) continue;
            BOOL interrupted = NO;
            for (NSString *entry in [fm contentsOfDirectoryAtPath:data error:nil]) {
                if ([@[@"save", @"saves", @"savedata"] containsObject:entry.lowercaseString]) {
                    interrupted = NO;
                    break;
                }
                if (![entry hasSuffix:@".assets.resS.aether-astc"]) continue;
                NSString *partial = [data stringByAppendingPathComponent:entry];
                if ([type(partial) isEqual:NSFileTypeRegular] &&
                    [type(partial.stringByDeletingPathExtension) isEqual:NSFileTypeRegular]) interrupted = YES;
            }
            if (interrupted) [fm removeItemAtPath:root error:nil];
            continue;
        }
        BOOL disposable = entries != nil;
        for (NSString *entry in entries) {
            if ([entry isEqual:(macPlayers ? @"Player.app" : @"Data")] || [entry isEqual:@"complete.json"]) continue;
            if (macPlayers && [entry isEqual:@"Player.log"] && [type([root stringByAppendingPathComponent:entry]) isEqual:NSFileTypeRegular]) continue;
            NSString *kind = type([root stringByAppendingPathComponent:entry]);
            if (([entry isEqual:@"SaveData"] || [entry isEqual:@"StreamingAssets"]) && [kind isEqual:NSFileTypeSymbolicLink]) continue;
            if ([entry isEqual:@"display.json"] && [kind isEqual:NSFileTypeRegular]) continue;
            // BindScripting places the iOS IL2CPP error log in the import root.
            if (!macPlayers && [entry isEqual:@"script.error"] && [kind isEqual:NSFileTypeRegular] &&
                [type([data stringByAppendingPathComponent:@"Managed/Metadata/global-metadata.dat"]) isEqual:NSFileTypeRegular]) continue;
            if ([entry hasPrefix:@"mono_crash.mem."] && [kind isEqual:NSFileTypeRegular] &&
                [entry rangeOfString:@"^mono_crash[.]mem[.][0-9]+[.][0-9]+[.]blob$" options:NSRegularExpressionSearch].location == 0) continue;
            disposable = NO;
            break;
        }
        if (disposable) [fm removeItemAtPath:root error:nil];
    }
}

static BOOL IsSteamModule(NSString *name) {
    NSString *base = name.lowercaseString.lastPathComponent;
    if (!base.length) return NO;
    if ([base hasPrefix:@"i:"]) base = [base substringFromIndex:2];
    return [@[@"steam_api", @"steam_api.dll", @"steam_api64", @"steam_api64.dll", @"libsteam_api.dylib"] containsObject:base];
}

static void MapOfflineSteam(NSXMLElement *root, NSString *compat) {
    for (NSXMLElement *element in [root elementsForName:@"dllmap"]) {
        if (IsSteamModule([element attributeForName:@"dll"].stringValue)) [element detach];
    }
    for (NSString *name in @[@"steam_api",@"steam_api.dll",@"steam_api64",@"steam_api64.dll",@"libsteam_api.dylib"]) {
        NSXMLElement *map = [NSXMLElement elementWithName:@"dllmap"];
        [map addAttribute:[NSXMLNode attributeWithName:@"dll" stringValue:[@"i:" stringByAppendingString:name]]];
        [map addAttribute:[NSXMLNode attributeWithName:@"target" stringValue:compat]];
        [root addChild:map];
    }
}

static BOOL SaveMonoConfig(NSXMLElement *root, NSString *file, NSError **error) {
    // The embedded Mono parser expects the configuration element as the first token.
    NSString *config = [root XMLStringWithOptions:NSXMLNodeCompactEmptyElement | NSXMLNodePrettyPrint];
    return [config writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:error];
}

// The Cocoa player exposes Contents as Application.dataPath. Keep user data
// in Resources/Data and make the same relative archive paths visible to scripts.
static NSString *ConfigureLegacyMacApp(NSString *app) {
    NSError *error = nil;
    NSString *contents = Child(app, @"Contents");
    NSString *data = Child(contents, @"Resources/Data");
    NSArray *entries = [Files() contentsOfDirectoryAtPath:data error:&error];
    if (!entries) return error.localizedDescription;
    for (NSString *name in entries) {
        NSString *alias = Child(contents,name);
        if (Exists(alias) || [name hasPrefix:@"."]) continue;
        if (![Files() createSymbolicLinkAtPath:alias withDestinationPath:Child(@"Resources/Data",name) error:&error])
            return error.localizedDescription;
    }
    NSMutableSet<NSString *> *media = [NSMutableSet set];
    NSString *plugins = Child(data,@"Plugins");
    NSDirectoryEnumerator *iterator = [Files() enumeratorAtPath:plugins];
    for (NSString *relative in iterator) {
        if ([relative.pathExtension caseInsensitiveCompare:@"dll"] != NSOrderedSame) continue;
        NSString *name = relative.lastPathComponent;
        if (IsSteamModule(name)) continue;
        NSData *bytes = [NSData dataWithContentsOfFile:Child(plugins,relative) options:NSDataReadingMappedIfSafe error:&error];
        if (!bytes) return error.localizedDescription;
        if (aether::unity::HasMediaAdapterABI({static_cast<const char *>(bytes.bytes), bytes.length}))
            [media addObject:name.stringByDeletingPathExtension];
    }
    NSString *compat = @"@executable_path/../Frameworks/libAetherUnityCompatibility.dylib";
    for (NSString *runtimeDir in @[@"Mono", @"MonoBleedingEdge"]) {
        NSString *file = Child(Child(contents,runtimeDir),@"etc/mono/config");
        if (!Exists(file)) continue;
        NSXMLDocument *xml = [[NSXMLDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:file] options:0 error:&error];
        if (!xml) return error.localizedDescription;
        for (NSString *module in media) {
            for (NSString *dll in @[module, [module stringByAppendingPathExtension:@"dll"]]) {
                NSXMLElement *map = [NSXMLElement elementWithName:@"dllmap"];
                [map addAttribute:[NSXMLNode attributeWithName:@"dll" stringValue:[@"i:" stringByAppendingString:dll]]];
                for (NSString *symbol in @[@"InitAspect", @"decodewebp", @"opdec_load", @"opdec_info", @"opdec_read", @"opdec_seek", @"opdec_free"]) {
                    NSXMLElement *entry = [NSXMLElement elementWithName:@"dllentry"];
                    for (NSString *key in @[@"dll",@"name",@"target"])
                        [entry addAttribute:[NSXMLNode attributeWithName:key stringValue:[key isEqual:@"dll"] ? compat : symbol]];
                    [map addChild:entry];
                }
                [xml.rootElement addChild:map];
            }
        }
        MapOfflineSteam(xml.rootElement, compat);
        if (!SaveMonoConfig(xml.rootElement, file, &error)) return error.localizedDescription;
    }
    // An assembly-specific dllmap takes precedence over Mono's global table.
    NSString *managed = Child(data, @"Managed");
    for (NSString *name in [Files() contentsOfDirectoryAtPath:managed error:nil]) {
        if (![name.lowercaseString hasSuffix:@".dll.config"]) continue;
        NSString *file = Child(managed, name);
        NSXMLDocument *xml = [[NSXMLDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:file] options:0 error:nil];
        for (NSXMLElement *element in [xml.rootElement elementsForName:@"dllmap"]) {
            if (!IsSteamModule([element attributeForName:@"dll"].stringValue)) continue;
            MapOfflineSteam(xml.rootElement, compat);
            if (!SaveMonoConfig(xml.rootElement, file, &error)) return error.localizedDescription;
            break;
        }
    }
    return nil;
}

// Older desktop games also save next to Application.dataPath (Contents on macOS).
// Mount that portable directory in the per-game copy only after signing the player.
static NSString *MountPortableSaves(NSString *app, NSString *bank, NSString *sourceData) {
    NSError *error = nil;
    NSString *mount = Child(app, @"SaveData");
    NSString *store = Child(bank, @"SaveData");
    NSString *old = [Files() destinationOfSymbolicLinkAtPath:mount error:nil];
    if ([old isEqualToString:store] && Exists(store)) return nil;
    BOOL realDirectory = !old && [[Files() attributesOfItemAtPath:mount error:nil][NSFileType] isEqual:NSFileTypeDirectory];
    if (!Exists(store)) {
        NSString *source = realDirectory ? mount : Child(sourceData.stringByDeletingLastPathComponent, @"SaveData");
        NSString *stage = Child(bank, NSUUID.UUID.UUIDString);
        BOOL directory = NO;
        if ([Files() fileExistsAtPath:source isDirectory:&directory] && directory) {
            if (![Files() copyItemAtPath:source toPath:stage error:&error]) return error.localizedDescription;
        } else if (![Files() createDirectoryAtPath:stage withIntermediateDirectories:YES attributes:nil error:&error]) {
            return error.localizedDescription;
        }
        if (![Files() moveItemAtPath:stage toPath:store error:&error]) {
            [Files() removeItemAtPath:stage error:nil];
            if (!Exists(store)) return error.localizedDescription;
        }
    }
    if (realDirectory) {
        NSString *backup = Child(app.stringByDeletingLastPathComponent, [@"previous-saves-" stringByAppendingString:NSUUID.UUID.UUIDString]);
        if (![Files() moveItemAtPath:mount toPath:backup error:&error]) return error.localizedDescription;
    }
    NSString *tmp = Child(app, NSUUID.UUID.UUIDString);
    if (![Files() createSymbolicLinkAtPath:tmp withDestinationPath:store error:&error]) return error.localizedDescription;
    if (rename(tmp.fileSystemRepresentation, mount.fileSystemRepresentation) != 0) {
        int code = errno; [Files() removeItemAtPath:tmp error:nil];
        return [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil].localizedDescription;
    }
    return nil;
}

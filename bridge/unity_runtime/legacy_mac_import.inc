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
static NSString *ConfigureLegacyMacApp(NSString *app, NSString *effekseer) {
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
    bool needsEffekseer = false;
    NSMutableSet<NSString *> *media = [NSMutableSet set];
    NSString *plugins = Child(data,@"Plugins");
    NSDirectoryEnumerator *iterator = [Files() enumeratorAtPath:plugins];
    for (NSString *relative in iterator) {
        if ([relative.pathExtension caseInsensitiveCompare:@"dll"] != NSOrderedSame) continue;
        NSString *name = relative.lastPathComponent;
        if (IsSteamModule(name)) continue;
        NSData *bytes = [NSData dataWithContentsOfFile:Child(plugins,relative) options:NSDataReadingMappedIfSafe error:&error];
        if (!bytes) return error.localizedDescription;
        if (IsEffekseer160b(name, bytes)) needsEffekseer = true;
        else if (aether::unity::HasMediaAdapterABI({static_cast<const char *>(bytes.bytes), bytes.length}))
            [media addObject:name.stringByDeletingPathExtension];
    }
    if (needsEffekseer && ![Files() copyItemAtPath:effekseer toPath:Child(contents, @"Frameworks/EffekseerUnity") error:&error])
        return error.localizedDescription;
    NSString *compat = @"@executable_path/../Frameworks/libAetherUnityCompatibility.dylib";
    for (NSString *runtimeDir in @[@"Mono", @"MonoBleedingEdge"]) {
        NSString *file = Child(Child(contents,runtimeDir),@"etc/mono/config");
        if (!Exists(file)) continue;
        NSXMLDocument *xml = [[NSXMLDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:file] options:0 error:&error];
        if (!xml) return error.localizedDescription;
        if (needsEffekseer) {
            for (NSString *alias in @[@"i:EffekseerUnity", @"i:EffekseerUnity.dll"]) {
                NSXMLElement *map = [NSXMLElement elementWithName:@"dllmap"];
                [map addAttribute:[NSXMLNode attributeWithName:@"dll" stringValue:alias]];
                [map addAttribute:[NSXMLNode attributeWithName:@"target" stringValue:@"@executable_path/../Frameworks/EffekseerUnity"]];
                [xml.rootElement addChild:map];
            }
        }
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

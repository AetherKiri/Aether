// Older desktop games also save next to Application.dataPath (Contents on macOS).
// Mount portable saves only in a completed private import.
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

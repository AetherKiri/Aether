# Game save export, WebDAV and iCloud Drive

Astryx game details contains a **Saves** section. **Export saves** packages the
selected game's save files and thumbnails as a ZIP, then opens the native share
chooser on Android, iOS and macOS. Other desktop platforms use a save-file dialog.
The browser preview only demonstrates the controls; native actions run in Godot.

## Manual WebDAV backups

1. On each device, open **Settings → Storage → Configure WebDAV** in Astryx.
   Enter the HTTPS URL of an existing WebDAV collection, a relative folder
   such as `Aether/Saves`, and a username and password. Use the final URL
   with a trusted certificate. Redirects and credentials in the URL are rejected.
2. Choose **Test connection**. This creates any missing folders, writes and
   reads a temporary file, moves it and deletes it. Choose **Save** to keep
   the configuration on this device. Testing alone does not save it.
3. Close the game and choose **Saves → Back up to WebDAV** in its details.
   On the other device, open the same game and choose **Restore from WebDAV**.
   Confirm before replacing matching files. On iOS, first turn off automatic
   iCloud sync for the game to prevent a later launch overwriting the restore.

Use the same folder name for the game on both devices. A standalone file
also needs the same filename. Give unrelated games different folder names.
The resolved engine and this name identify one backup per game, regardless
of its editable library title or the device's absolute path. The remote file
is `<sha256>.zip`, where the hash covers the UTF-8 JSON array of engine and
name. The ZIP itself records that name and engine for verification. The
details page shows the last operation on this device and the creation time
of the last backup it successfully uploaded or restored. Opening details
does not contact the server. WebDAV transfers are manual.

The app uses HTTP Basic authentication over HTTPS. Choose a server you trust
with the ZIP contents and preferably a dedicated account or app password.
Configuration is stored in Apple Keychain, Android Keystore-backed encrypted
storage, Windows Credential Manager or Linux Secret Service (requires
`libsecret-1.so.0` and an unlocked keyring). No plaintext fallback is used.
Changing the server or username requires entering the password again.
Clearing settings forgets this device's credentials and transfer history
and leaves the remote archives in place.

The server must support `MKCOL` for nested folders, `PUT`, `GET`, `MOVE` with
replacement in the same collection, and `DELETE` for temporary files. Aether
validates the ZIP locally, uploads a uniquely named staging file, and checks
the entire file by reading it back before publishing with `MOVE`. This
costs one extra download per backup. A failed transfer or verification
before the move leaves the previous ZIP in place. Final replacement depends
on the server's move semantics. If the reply to a move is lost, the new
backup may already be present. Unreachable servers can retain orphaned
`.partial` files. Restores use the same validation, local backup and rollback
as other ZIP imports. Aether validates the local backup before replacing files.

## iCloud Drive

On iOS, **Automatic iCloud sync** is a per-game switch, off by default. It is
stored as `saves.icloud_auto_sync` in that game's `aether_config.json`. Enabling
it, or starting an enabled game, first looks for the game's save directory under
`aether/Games/<game-folder-name>/` in the app's iCloud Documents container.
RealLive uses `savedata_rs`, and the default directory is `savedata`. If that
directory exists in iCloud, a complete download replaces the corresponding
local directory. Otherwise the local saves are uploaded. The folder name
identifies the game, independently of its editable library display title.
Standalone archives need their own game folder.

While a game is running, a utility worker checks local savedata every second.
Only changed files are copied; local deletions propagate to this game's cloud
bank. Closing or backgrounding the game requests a final check. The OS performs
the subsequent network upload. Missing accounts, unresolved conflicts and I/O
errors are reported, not treated as an empty cloud bank. Downloads finish in a
visible work folder before replacing local data, with recovery across the final
rename. No other game's bank is enumerated or modified. ZIP export covers
engine-specific storage outside the directory used for automatic sync.

On macOS, **Upload to iCloud** and **Sync from iCloud** retain the manual system
folder picker and security-scoped bookmark. Each trimmed display name gets a
readable folder plus a name hash containing `saves.zip`. Names and engines must
match before restoring. This manual ZIP format is separate from iOS automatic
savedata sync. Restoring a ZIP confirms the action, validates the archive and
backs up existing saves to `user://save_backups/<game-folder>/<timestamp>.zip`.
It replaces matching files and retains files absent from the ZIP; failed writes
are rolled back. Transfers capture the selected game before asynchronous work.

## LucaSystem

Launch the game once before importing an Aether archive. The player identifies the installation and copies any matching records from the previous profile. Aether exports and syncs only the game's `savedata/luca/` directory. Back up this directory before switching builds or script editions.

The player can read supported Windows story slots from `savedata/` or `savedata/remote/`. Keep each `dataNNN.dat` with its optional `.info` and `.thm` files. These files remain read-only and stay outside Aether archives and cloud restores. An Aether save takes precedence over a Windows slot with the same number. Removing the Aether copy reveals the original again. This import handles supported dialogue and choice states. Global unlocks and export to Windows are outside its scope.

## iOS signing setup

The app target requires iCloud Documents and container `iCloud.<bundle-id>`.
The default production container is `iCloud.com.liuyu.aether.aether`.

1. In Apple Developer, register that identifier under **Identifiers → + →
   iCloud Containers**.
2. Edit the host App ID, enable **iCloud**, and associate the container using
   **Edit**. Save the App ID. In Xcode the service is **iCloud Documents**.
3. Regenerate the host App Store distribution provisioning profile. Preserve its
   existing App Group capability. The import extension profile is unchanged.
4. Replace GitHub secret `IOS_PROVISIONING_PROFILE_BASE64` with the new profile's
   Base64. The packaging script validates both container identifier entitlements
   and the `CloudDocuments` service before altering signing settings.

See Apple's [iCloud configuration](https://developer.apple.com/documentation/xcode/configuring-icloud-services)
and [container registration](https://developer.apple.com/help/account/identifiers/create-an-icloud-container).
Actual account access, provider download and cross-device network delivery require
an entitled device build; filesystem tests do not validate them.

## Import and cache storage

Sharing queues a small in-place bookmark; the app copies game bytes directly into
`Games/Importing-<UUID>/payload`, with a bounded 1 MiB buffer. Publishing uses a
same-volume rename, not a second full copy. Cancellation removes the partial
copy; startup cleans interrupted marked work. Old app-owned hidden staging is
migrated or made visible for recovery. A provider must supply an in-place URL.

The game-detail **Cache** section measures disposable per-game storage and offers
**Clear**. New runtime caches live under `cache/games/<path-hash>`; known legacy
per-game caches are included. Clearing never removes savedata. iOS game deletion
removes the game and these caches directly, without a hidden trash directory.
Unattributed shared caches from old versions are not assigned to arbitrary games.

## Archive and storage contract

`game_save_locations.gd` maps runtime-owned locations to logical save banks. The
ZIP contains `main/<relative-save-file>` and `aether-save.json` with the game name,
engine, format version, file lengths and SHA-256 hashes. It contains no absolute
host paths. Save locations come from the current host, never from archive input.

Silky, NekoSDK, C,system, Malie, EAGLS, ATS and Tmr-Hiro use `savedata/` in
the launch directory. When a library folder contains a nested game, exports,
restores and automatic sync follow the resolved launch directory and runtime.
The imported folder name still identifies the game in automatic iCloud sync.

Aether writes new System 1–3, System 3.5/3.9, System 4, MAGES, RFVP, SoftPal, Minori and TyranoScript progress beneath `savedata/` in the game folder. RFVP separates scripts and encodings; MAGES separates profiles. WA2 keeps its existing slots in the game root and stores global flags in `savedata/wa2/`. Flash stores SharedObjects next to the SWF under `savedata/flash/`. A Flash folder may hold objects shared by several SWFs, so this folder is not offered as a single-game save archive.

When the game next opens, Aether copies identifiable old saves into the new location without replacing an existing local bank or deleting the originals. Flash migrates each old object when the game requests it. The game folder must be writable for these engines; when preparation fails, Aether leaves the old files intact rather than writing a new save in the old location. Move or copy the whole game folder after migration to keep its local saves.

Older Minori saves are shared and do not name their game. If they all belong to the selected game and the local save folder is empty, open the game's **Saves** section and choose **Recover Legacy Saves**. Aether copies recognized slots and the shared system file only after you confirm. If only an old `system.dat` remains, keep it as a backup; Aether cannot identify its game or safely offer automatic recovery.

Save archives use the current game bank, not the entire game or application data directory. The resolver can read some identifiable legacy banks before the first launch; downloads write to the game folder. Launch and close SoftPal or RFVP once before syncing so the provider can migrate any legacy bank. Cache, font-cache folders, and migration markers are not part of the archive.

Archives are bounded to 10,000 files, 128 MiB per file and 1 GiB total. Import
checks the ZIP directory before decompression and rejects traversal, symlinks,
case-duplicate paths, unknown banks, encryption, corrupt hashes and mismatched
game identities. Android shares a temporary copy through a dedicated, unexported
FileProvider restricted to its save-sharing cache directory, with temporary read
permission. Share copies remain available for receiving apps and are pruned on
later exports after 24 hours. Cloud staging files are removed when finished.

## Focused checks

Run with the repository's Godot binary and `--headless --path apps/godot_app`:

- `--script res://tests/game_local_save_test.gd`: migration, portable saves, explicit Minori recovery, and protection of existing local saves.
- `--script res://tests/game_save_archive_test.gd`: round trips, identity checks,
  traversal/link rejection, backup and partial-write rollback, engine banks.
- `--script res://tests/game_cache_test.gd`: cache size, isolation, savedata
  preservation and permanent deletion.
- `--script res://tests/game_save_sync_test.gd`: defaults, config persistence,
  launch gating and runtime lifecycle.
- `--script res://tests/game_save_transfer_test.gd`: delayed callbacks after
  navigation, concurrent-operation rejection, WebDAV restore across two
  separate game roots, display-name changes, corruption and backup retention.
- `--script res://tests/astryx_shell_test.gd`: save controls, sync confirmation,
  iOS deletion wording and equal confirmation-button sizes, default UI choice.

From the repository root, run `python3 tests/webdav/test_webdav.py -v` with
a C++17 compiler, pkg-config, libcurl development files and OpenSSL. A local
HTTPS fixture exercises certificate and password failures, interrupted
requests, cancellation, byte verification and failure to publish. For device
checks use two installations with different library titles, verify a restored
slot in the game, and check that wrong credentials and cancelled transfers
preserve the previous local and server copies.

Native share UI and iCloud account/network behavior additionally require device
checks. Local tests do not prove cross-device iCloud delivery.

# Game save export and iCloud Drive

Astryx game details contains a **Saves** section. **Export saves** packages the
selected game's save files and thumbnails as a ZIP, then opens the native share
chooser on Android, iOS and macOS. Other desktop platforms use a save-file dialog.
The browser preview only demonstrates the controls; native actions run in Godot.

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

## Moving Godot game cards to Flutter

Use **Settings → Storage → Export game library cards** in Godot. In Flutter on
macOS, iOS or Android, use **Games → Import → Godot game cards** and select the
exported JSON. Flutter also reads an existing `aetherkiri_games.json` catalog.

For each card, choose its game folder in the system picker. Flutter imports
the display name, play history and relative launch choice, and identifies the
runtime from the authorized game folder. When the original launch file is
missing, the card stays available for retry. An existing Flutter card retains
its own title, history and launch choice.

For a card that opens an XP3, HCB or EXE directly, choose the folder containing
that file. Flutter keeps the selected file as the launch target and uses the
folder's access for adjacent resources and saves. Separate direct files in
that folder can have separate library cards.

For an archive card that points to an AIN or `.a` file, choose the folder
containing that file. Flutter keeps the filename on the card and checks that
the folder is recognized by an engine that launches from a directory. That
engine opens the folder and uses its existing saves.

The card file carries library metadata. Game files, text settings and saves
continue to come from the selected game folder and the engine's existing
storage rules. Keep the original folder when linking a game that already has
local progress.

## Archive and storage contract

`game_save_locations.gd` maps runtime-owned locations to logical save banks. The
ZIP contains `main/<relative-save-file>` and `aether-save.json` with the game name,
engine, format version, file lengths and SHA-256 hashes. It contains no absolute
host paths. Save locations come from the current host, never from archive input.

Aether writes new System 1–3, System 3.5/3.9, System 4, MAGES, RFVP, SoftPal, Minori and TyranoScript progress beneath `savedata/` in the game folder. RFVP separates scripts and encodings; MAGES separates profiles. WA2 keeps its existing slots in the game root and stores global flags in `savedata/wa2/`. Flash stores SharedObjects next to the SWF under `savedata/flash/`. A Flash folder may hold objects shared by several SWFs, so this folder is not offered as a single-game save archive.

When the game next opens, Aether copies identifiable old saves into the new location without replacing an existing local bank or deleting the originals. Flash migrates each old object when the game requests it. The game folder must be writable for these engines; when preparation fails, Aether leaves the old files intact rather than writing a new save in the old location. Move or copy the whole game folder after migration to keep its local saves.

Older Minori saves are shared and do not name their game. If they all belong to the selected game and the local save folder is empty, open the game's **Saves** section and choose **Recover Legacy Saves**. Aether copies recognized slots and the shared system file only after you confirm. If only an old `system.dat` remains, keep it as a backup; Aether cannot identify its game or safely offer automatic recovery.

In the Flutter host on macOS, iOS and Android, select the old data folder that contains the `save/` subfolder and the optional `system.dat` file. On iOS the old Aether folder may be available in Files. For a folder held in a different app's private storage, select a copy of the folder that you can open in the system file picker. If the old app already recovered the files into the game folder, move the whole game folder or export its saves as a ZIP. When automatic iCloud sync is enabled, an existing cloud save bank takes precedence on the next launch.

Save archives use the current game bank, not the entire game or application data directory. The resolver can read some identifiable legacy banks before the first launch; downloads write to the game folder. Launch and close SoftPal or RFVP once before syncing so the provider can migrate any legacy bank. Cache, font-cache folders, and migration markers are not part of the archive.

For a SoftPal game whose saves are still in the old Godot app, open its details
in Godot and choose **Export saves**. A build with the SoftPal provider can
export the old bank associated with that game's script when the game-local
bank is absent or empty. This also works with read-only game files. After
importing the game in Flutter, launch and close it once to initialize
`savedata/softpal`, then choose **Restore from backup** and select the ZIP.
Use the same game title in both hosts so the archive can identify the game.

For Artemis games with a configured `Save` or `SaveData` directory, Godot
and Flutter can export the game's scoped legacy saves before launching it.
If the game has local saves, the export uses those. Flutter restores the ZIP
into the directory configured by the game.

A library card can show KiriKiri for a folder that also contains an Artemis
project. When the automatic directory launch selects Artemis, Godot and
Flutter use Artemis save locations and write `artemis` in the ZIP manifest.
An explicitly selected XP3 continues to use KiriKiri save handling. Restore
checks the game title and runtime in the manifest before touching local saves.

For ADVHD, **Export saves** can also read the old bank for the selected
game's own ID. This works from a read-only game folder. A game with local
progress or an existing migration marker keeps its local bank as the export
source. Flutter restores the selected ZIP to the game's `savedata` folder.

For CatSystem2, Godot exports from the game's `savedata` folder when it
exists. Otherwise it looks up the native provider's bank for that game's
canonical folder path, then checks the older Godot bank for the same game.
Import the game into Flutter with the same display title and choose **Restore
from backup** to place the ZIP contents in the Flutter runtime's save bank.

For ONScripter, Godot exports the game's local `savedata` or its per-game
application bank. The export fills missing ONS save files from the game's
current application bank, the older bank and recognized files in the game
folder, in that order. It leaves the original files in place. To transfer
the ZIP, use the same game title in Flutter and select **Restore from backup**.

For BGI/Ethornell, Godot exports an existing game-local bank first. For a
game using application storage, it looks for the bank keyed by the game's
launch folder and can also read the older Godot key. This exports the selected
game's database and slots. Use the same game title in Flutter to restore the ZIP.

For CMVS, Godot uses the game's `savedata` directory when it exists. Otherwise
it looks up the application bank for the resolved game folder, including when
the game was opened through a directory alias. The ZIP contains portable game
and system saves, their supported backups, and CMVS/CVNS configuration files.
Restore the ZIP in Flutter using the same game title.

Flutter exports and restores CMVS saves in the game-local directory when the
runtime can write there. For a read-only game, both actions use the runtime's
per-game application bank. Older ZIPs can contain lock and migration files.
Aether verifies those entries as part of the archive and keeps the destination's
lock and migration state in place.

For YU-RIS, Godot can export an older per-game application bank even when the
game's `savedata` directory already contains cache files or system metadata.
An existing local save or migration marker keeps the local bank authoritative.
The ZIP carries progress and companion files without moving the original bank.

For SystemC, Godot and Flutter can export a matching legacy global save and
any missing numbered slots before first launch. The game’s current files win
when both locations contain the same slot. A local global save keeps the
whole bank local. Export reads the legacy files in place, using the same game
identity and slot limits as playback.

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
  navigation, concurrent-operation rejection, cancellation and backup retention.
- `--script res://tests/astryx_shell_test.gd`: save controls, sync confirmation,
  iOS deletion wording and equal confirmation-button sizes, default UI choice.

Native share UI and iCloud account/network behavior additionally require device
checks. Local tests do not prove cross-device iCloud delivery.

# Per-game text encoding and fonts

In Flutter on macOS, iOS and Android, **Game details → Game information**
shows the encoding and font controls supported by the current engine. Changes
save automatically and apply on the next launch. Use the system file picker to
import a font, preview it, or restore the engine default. In the Godot Astryx
shell, **Game information** continues to use Save and Cancel for its draft.

| Flutter engine | Explicit text encodings | Font override |
| --- | --- | --- |
| ONScripter Yuri, RFVP | CP932 / Shift-JIS, GBK, BIG5, CP949, UTF-8 | TTF / OTF |
| YU-RIS, SystemC, Majiro, BGI, ADVHD, Escu:de, SoftPal, CatSystem2 | CP932 / Shift-JIS, GBK, GB18030, BIG5, CP949, UTF-8 | TTF / OTF |
| KaGuYa | CP932 / Shift-JIS, GBK, GB18030, BIG5, CP949, UTF-8 | Edition font from the provider |
| EntisGLS | Native Unicode | TTF / OTF |

Native Unicode representations remain intact: ADVHD's modern UTF-8 scripts
and SoftPal's native translation dictionaries are not reinterpreted as legacy
bytes. Encoding selection controls the applicable byte-text path; it does not
translate text or add glyphs missing from a chosen font.

Settings live in `aether_config.json` in the game's library directory:

```json
{
  "text": {
    "encoding": "GBK",
    "font_file": "aether_fonts/<content-sha256>/MyFont.otf"
  }
}
```

Both fields use `""` to inherit the engine's existing behavior. Each launch
rereads the game-local file.

For YU-RIS, SystemC and RFVP, Godot migrates a previously saved library-only
encoding to `text.legacy_encoding` during library reconciliation when it can
identify and write the original game folder. Copy the whole game folder to
bring that choice into Flutter. In Android Flutter, selecting the same source
folder again can bring the fallback into an existing managed copy. The copy
keeps its current files and any encoding choice already made in Flutter.

For a read-only game folder, use **Export legacy encoding** in the Godot game
details to save `Aether Game Text.json`. Open the corresponding Flutter game
details and choose **Import legacy encoding**. The file includes the runtime
and encoding. Flutter stores this fallback in app storage for the chosen game
and keeps the original folder intact. An existing game encoding takes priority.
Choose **Automatic (game default)** to clear the imported fallback.

An explicit nonempty `text.encoding` takes priority. YU-RIS and SystemC apply
Lua patch settings next. A valid engine environment override takes priority
over the migrated fallback. Choosing **Automatic (game default)** suppresses
the migrated fallback and keeps the engine's other defaults available.

On Flutter, selecting a valid TTF or OTF up to 32 MiB copies it to
`aether_fonts/<SHA-256>/<original-filename>`. Repeated imports reuse that
path. Preview loads the stored font. Reset clears `font_file` and retains the
files in the game directory. The relative path keeps the selection portable
when you move the whole game folder. Godot commits its copy when you select
Save.

A shared native loader reads the file for both launch paths. ONScripter and
RFVP apply it during startup. Majiro reads it before opening the standalone
session. KaGuYa reads the encoding and resolves the font in its provider.
The other supported engines use their GameHooks consumers. YU-RIS separates
the imported game root from its detected system directory. RFVP retains the
library root when the selected HCB entry is nested below it.

JSON uses canonical encoding names from the table (`CP932`, not its UI alias).
Configurations are limited to 1 MiB. The editor preserves unrelated fields,
including `rendering`, and replaces the JSON atomically. Failed saves have a
retry action. If the JSON write fails after a new font copy, the editor removes
that copy. A malformed file is preserved for repair. Clear a missing font with
**Use default font** in Flutter or with **Reset** and **Save** in Godot.

### Validation

The standalone macOS contract is available with `BUILD_NATIVE_HOST=ON`.

```sh
cmake --build out/macos/debug --target aether_game_text_settings_tests aether-native-game-text-contract
out/macos/debug/bridge/game_hooks/aether_game_text_settings_tests
ctest --test-dir out/macos/debug -R native-game-text-contract
godot --headless --path apps/godot_app --script res://tests/game_text_config_test.gd
godot --headless --path apps/godot_app --script res://tests/game_render_config_test.gd
godot --path apps/godot_app --script res://tests/astryx_shell_test.gd
```

These cover the engine settings contract, Lua priority, session isolation,
font import/reset, invalid input, legacy migration, launch options and actual
phone/tablet editor geometry. Flutter tests exercise game details across the three platforms and verify that
only the available text controls appear. Physical device playback is checked
separately.

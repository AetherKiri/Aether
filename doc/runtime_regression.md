# Runtime regressions on macOS and iPad

`tools/run_runtime_regression.py` runs a JSON case in a visible Godot app, drives
the existing player input API, checks runtime state after each action, and
collects a structured result plus console logs. It captures no images.

The installed app or Godot project must include
`res://scripts/runtime_regression_probe.gd`. Normal launches do not run it.
The host tool enables the probe explicitly using CLI probe environment variables
on macOS and the existing one-shot request file on iOS. Long iOS cases stay out
of the process launch arguments. Every run gets a new writable directory beneath
`user://regressions/`. Engine saves and settings go into that directory.
`--seed` optionally copies an existing writable-state tree into the isolated
directory; it never passes the original save directory to the engine.

## LucaSystem

A Godot probe checks provider routing, input and frame delivery. For normal playback, leave the startup script blank. Use an isolated installation root, link only its `files` directory and copy the original EXE into that root. Give each run its own writable profile. Keep captures, logs and saves outside version control.

With the optional `packages/AetherLuca` checkout, build the standalone test suite with `BUILD_TESTING=ON`. Use `luca-host-test` for the host contract and `luca-diff-harness` for synthetic comparator checks. For a same-build comparison, follow **Original recordings** in the package README. Match the executable, assets, patch set, language and initial state, then compare input, frames and timing at the same logic steps. A skipped recording or a startup resource lookup leaves playback unverified. Record device audio and real-time movie timing separately.

## Run a case

macOS, with a built native extension in the project:

```sh
python3 tools/run_runtime_regression.py /path/to/case.json \
  --platform macos --project apps/godot_app \
  --user-data-dir '/path/to/the/project/user-data-directory' \
  --game '/path/to/game' --seed /path/to/writable-state-copy \
  --output /path/to/regression-artifacts
```

For an exported macOS app, replace `--project` with `--app`:

```sh
python3 tools/run_runtime_regression.py /path/to/case.json \
  --platform macos --app out/godot/macos/debug/Aether.app \
  --user-data-dir '/path/to/the/app/user-data-directory' \
  --game '/path/to/game' --output /path/to/regression-artifacts
```

This launches the bundle's executable and its packaged resources directly.
It also works with export templates that disable `--path` overrides.

iPad, with the development app already installed and trusted, the game already
in its Documents directory, and the device unlocked:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
python3 tools/run_runtime_regression.py /path/to/case.json \
  --platform ios --device DEVICE_ID --bundle DEVELOPMENT_BUNDLE_ID \
  --pointer-input touch \
  --game 'Documents/Games/Game' --seed /path/to/writable-state-copy \
  --output /path/to/regression-artifacts --timeout 240
```

`--game` overrides the case's `game_path`. The iOS path uses the same relative
Documents convention as the existing game launch probes. The host tool launches
the app, polls its persisted report, and requires a `cleanup_complete` event
written after the engine is destroyed. A preceding `passed` event alone is
insufficient. It then checks the launched process's identity and stops that
process, without waiting for the iOS app to exit itself. Assertions, crashes,
launch failures, incomplete teardown, and timeouts return nonzero. A locked
device must be unlocked before a run can start.

For a currently locked iPad, `--prepare-only` queues the case using the existing
one-shot probe request file. The next normal launch consumes the request,
executes the case, and saves its result and cleanup event. Stop and relaunch the
app afterwards to return to normal use.
The host summary records the device's `result_source`. Retrieve it afterwards
with `devicectl device copy from` using the same app data-container domain.
A prepared case is not a passed test. This option runs one case on one launch;
it does not enable recurring background execution.

Each artifact directory contains the effective case, `regression-result.json`,
and `summary.json`. macOS saves console output; iOS saves the device probe log
and SDK command results, including the engine cleanup status and process ID.
Keep these artifacts and game-specific cases outside the public repo;
private runtime packages own cases requiring private callback identifiers.
Run directories are retained for investigation and can be removed afterwards.
Reports are replaced atomically so device polling cannot observe a partially
written JSON document. A reported runtime error fails the current action even
when normal library playback owns the engine ticks.

## Case format

```json
{
  "name": "return-to-saved-line",
  "surface_size": [1280, 720],
  "startup_timeout_frames": 1800,
  "steps": [
    {
      "type": "wait",
      "label": "dialogue-ready",
      "until": [{"field": "dialogue_active", "equals": 1}]
    },
    {"type": "snapshot", "label": "saved-line"},
    {"type": "key", "key_code": 13, "after_frames": 90},
    {
      "type": "assert",
      "conditions": [{"field": "dialogue_key", "changed_from": "saved-line.dialogue_key"}]
    }
  ]
}
```

Actions are `move`, `click`, `tap`, `two_finger_tap`, `virtual_mouse_click`,
`virtual_key`, `key`, `wait`, `snapshot`, `assert`, `frame_region`, `frame_pacing`, and `reopen`. Pointer
coordinates use the source frame's pixels. A click can select a visible, enabled
button with a partial `button` dictionary instead of coordinates, or use
`point_from` to find a saved rectangle (`x`, `y`, `w`, `h`).

A `frame_pacing` action measures normal playback over 2–3600 host frame
intervals (180 by default). The result includes average and minimum FPS,
the worst frame interval, 1% low FPS and the minimum one-second rolling FPS.
Providers that expose a frame serial also report how many source frames they
produced. Set `"minimum_fps": 30` to fail the case if any sampled interval
exceeds the frame budget. Setup and snapshot collection take place outside
the timed sample. Optional `key_events` take a zero-based `frame`, a
`key_code` and a Boolean `pressed` so the sample can include input-driven
scene changes.

For a `frame` action, set `"enhanced_size": [1440, 1080]` to require active
frame enhancement and a game texture of that size. Choose the dimensions
for the source aspect ratio and output setting. The check fails on fallback
even if a normal scaler produces the requested dimensions. Run it on a
graphics backend with compute support using the game's normal launch path.

`frame_region` records the SHA-256 of a source rectangle and its displayed
viewport region after presentation. Supply a `label` and `rect` as
`[x, y, width, height]`. A later action can name that label in `matches`
or `differs_from` and check every displayed frame in a sequence with `frames`
(1–240). Region readback runs separately from frame pacing measurements.

`tap` converts the target from source-frame pixels to viewport coordinates and
passes a press and release through the app's normal ScreenTouch handler. This
exercises coordinate mapping, gesture classification, suppression, and the
mobile delayed-release path. The step fails if the coordinates do not round
trip, input is suppressed or rejected, or the release does not finish.
`--pointer-input touch` (or `"pointer_input": "touch"` in the case) makes every
`click` use this path. Use it for iOS button regressions; ordinary `click`
defaults to direct player pointer input. Touch supports only the primary
button; `hold_frames` defaults to 1 and larger values also exercise stationary
holds. Set `hold_frames` to 0 for pointer actions to deliver press and release
without advancing a frame between them, covering short taps and clicks.

`virtual_mouse_click` opens the production virtual-control panel in
`Mode: Mouse`, moves its cursor using ScreenTouch/ScreenDrag trackpad gestures,
then taps the trackpad at a separate finger position. The real gesture
recognizer generates the click through its connected application handlers.
It verifies the cursor mapping, emitted button order, same-frame button edges,
and successful forwarding. The finger is held for 3 frames by default; Mouse
mode still emits both native edges together on release.
`--pointer-input virtual_mouse` makes every `click` use this path on either platform.
`virtual_key` presses a visible virtual button selected by its `control`
property (default `escape_button`) through its button-down/up signals.
It checks forwarding and rejects player input errors. Follow it with a
`wait` for the expected game state to verify what the key did.

`two_finger_tap` sends two simultaneous contacts through the same handler and
requires a forwarded secondary gesture. It exercises two-finger return without
bypassing gesture recognition by sending a native right-click directly.

Conditions use dot paths through dictionaries and arrays. Supported comparisons
are `equals`, `not_equals`, `same_as` and `changed_from` (against a named
snapshot), `contains` (a partial dictionary inside an array), and `not_contains`
(no matching array item). Missing fields
or snapshot references fail the condition. `until_any` accepts alternative
condition arrays, useful when a saved setting controls a confirmation dialog;
`when` makes an action conditional. Finish such a flow with a destination
assertion so either branch must reach the intended state.

State snapshots include a generic `host` dictionary with `library_visible`,
`route`, `library_mode`, `game_running`, and `frame_texture_cleared`. An exit
case should wait for `host.library_visible == true`, `host.library_mode ==
"game"`, and the cleared frame texture. A stopped interpreter alone does not
prove that the application returned to the library. Once the library is
visible, the probe observes UI frames without querying or ticking the destroyed
engine handle.

To verify a game's own END/QUIT command, drive that game's exit button and
confirmation dialog, then assert the library destination. Include cancellation
and another confirmed exit after reopening. The `exit_to_library` action tests
the application's return path; it does not exercise a game's exit notification.
After engine destruction, use `host` conditions for the library wait: runtime
fields such as `runtime_error` are absent from that state.

`reopen` requires the library to be visible, recreates the player handle, and
opens the same game using the probe configuration and isolated writable root.
Follow it with runtime-specific startup assertions and another exit to test
repeated sessions in one app process.

Waits have a wall-clock `timeout_ms` (default 15000) and require `stable_frames`
consecutive matches (default 3). Other actions support `after_frames`; click and
key actions also support `hold_frames`. The host has a separate overall
`--timeout` watchdog for stalls that prevent the probe from running.

These checks cover engine input, touch handling after Godot dispatch, runtime
navigation, save restoration, and render-state metadata. They do not compare
visual pixels, exercise physical touch hardware, or test OS event dispatch.
Use precise target identities and cleared navigation flags as
the success criteria; absence of an error message alone is insufficient.

## CMVS library restart

`tests/profiles/cmvs_library_reopen.json` covers Amatsutsumi
(`アマツツミ`, also distributed as `天津罪`): open through the library, start,
advance 20 times, exit to the library, reopen, and exit again. It checks that
both exits destroy the engine handle and release the frame texture. Let the
startup animation finish before comparing the `title_before` and
`title_after_reopen` frame hashes; an intermediate logo transition can be black.

CMVS uses `<game>/savedata` even when the probe has an isolated writable root.
Run this case against a disposable copy of the entire game directory, including
its saves. Do not use `--seed` alone to isolate CMVS writes. A useful fixture
contains an existing native `system.dat` and `save870.dat` that normally resume
the story on launch.

The apparent retained runtime was a disk auto-load: an independent process also
restored the story. Aether already destroys the host on exit. Its CMVS provider
now selects the core's reviewed skip-auto-resume policy before the first tick.
Only the recorded startup flag is cleared in memory; save files remain and
manual loading still works. Standalone CMVS hosts keep native behavior unless
they explicitly select this policy.

The dependency update integrates cmvs-rs main `34fdb7e` into Aether's adaptation
branch, retaining PKP overlays, translated glyphs, local saves and platform
hooks. It uses the new core/font encoding APIs instead of maintaining the old
per-message encoding fields.

Validated on Apple Silicon macOS with the full Debug app and Internal enabled:
both title hashes matched after 20 advances, the story hash differed, and both
exits reported an uninitialized engine and cleared texture. The host's
`amatsutsumi_game_savedata_survives_player_restart` regression also creates a
native resume state, checks default auto-load versus fresh launch, then loads
and resaves a manual slot with identical gameplay snapshot bytes. The original
installation's nine save files were unchanged. This case has not been run on
a physical iPad.

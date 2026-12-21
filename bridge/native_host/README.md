# Native runtime host

`aether_native_host` is a C++ library for frontend adapters. It owns one native
engine session handle at a time and registers the linked providers that support
shared sessions. KiriKiri uses the services installed by the Godot extension
or the standalone Agent host. The supported Providers are ONScripterYuri,
AliceSoft System 1–3, XSystem 3.5/3.9, WA2, Minori, N2System, SystemNNN, and
ShiinaRio, when built for the current configuration.

Create a `RuntimeSession` with an `engine_create_desc_t`, configure and open the
game through the existing engine API, then call `Close()` to release the handle
before starting another session. The handle returned by `handle()` is borrowed.
The caller serializes session operations on its host thread. This stage moves
session creation and teardown. The Godot adapter still drives ticks, input,
frame reads, audio, and platform services.

## Shared launch routing

`aether_launch_router` builds without a UI SDK. Call `ResolveLaunch` with
the game path, source, selected entry, startup script, host preference, and
release channel. Pass the capabilities of the running build. Standalone
frontends using `RuntimeSession` can call `RegisterProviders()` once before
routing. It returns the native session IDs that are backed by a registered
Provider. It reuses Godot's existing registrations and registers any missing
linked Providers for standalone hosts. Starting subsequent sessions reuses
that capability list. `RegisteredLaunchProviders()` returns the full ABI
registry, including Providers that use the existing Godot session.

The result includes the detected and launch runtime IDs, target player,
game root, final entry, engine option, startup script, provider status and
host decision. Dedicated TyranoScript and Ren’Py entries are relative to the
returned root. The Flash entry is a full SWF path. The `deferred` Provider
status leaves engine-level `auto` dispatch to the ABI as before. A missing
explicit Provider blocks the launch. A missing native session selects the
same runtime’s existing host and records `native_session_unavailable`.

Godot supplies virtual filesystem access and passes its legacy detector as
an override when the user selects it. It handles file access authorization,
save sync, and actual player startup. The independent route tests run in
the game detection CTest suite. macOS and Linux Godot CI also launch ONS in
both hosts, open a manually selected XP3, and launch a synthetic System3 game
and a synthetic XSystem35 game through both session hosts. Both fixtures
reopen their save on the other host.

WA2 uses the existing audio command and completion adapter. Minori uses
the existing movie presentation and platform replies. Both retain the same
cache and writable paths across session hosts. On desktop, N2System loads
its NativeAOT bundle from `n2system-runtime` beside the binary containing
the Provider. Standalone desktop hosts can stage the bundle with
`tools/stage_n2system_runtime.py` and the generated
`n2system-runtime-publish.txt` manifest. Android packages the JNI libraries
and iOS links the NativeAOT archive using the existing platform build rules.

## Standalone KiriKiri Agent host

The optional `krkr-agent-host` drives the KiriKiri legacy runtime through
`engine_api` without loading the Godot extension. It exposes a line-delimited JSON protocol on stdin/stdout for deterministic
`observe`, `tick`, `click`, `press_key`, `text`, `scroll`, and `a11y_tree`
actions. Each successful action returns a PNG frame path, plugin diagnostics,
structured events, and drained startup logs. Unknown actions return an error.

Build on desktop with the installed vcpkg dependencies:

```sh
cmake -S . -B out/krkr-agent -G Ninja \
  -DCMAKE_BUILD_TYPE=Debug -DMACOS=ON -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DVCPKG_TARGET_TRIPLET=arm64-osx \
  -DAETHERKIRI_RUNTIMES_DEFAULT=OFF -DAETHERKIRI_ENABLE_INTERNAL=OFF \
  -DBUILD_GODOT_EXTENSION=OFF -DAETHERKIRI_BUILD_KRKR_AGENT_HOST=ON
cmake --build out/krkr-agent --target krkr-agent-host krkr2-native-host-contract
ctest --test-dir out/krkr-agent -R '^(krkr2-native-host-contract|krkr-agent-protocol-contract)$' --output-on-failure
```

Run it with `krkr-agent-host <game-root> <state-directory> <capture-directory>
[<startup-script>] [--enable-repl] [--dap-port <port>]`. The process sends one
`ready` JSON object after startup, then accepts one action object per line.
For example:

TJS expressions and scripts run on the engine owner thread through the `repl`
action. Enable it explicitly with `--enable-repl`; without that flag, requests
are rejected. The `a11y_tree` action snapshots live window layers with role,
label, bounds, visibility, enabled state, and action ownership.

`--dap-port` starts a loopback-only DAP server. Port `0` asks the OS to choose a
port; `ready.dap_port` reports the result. The server supports line breakpoints,
continue, step-in/over/out, pause, stack trace, and TJS expression evaluation.
It reports one TJS thread and one frame; local-variable inspection is not yet
available. Evaluation runs on the paused TJS thread.

```json
{"id":1,"action":"observe"}
{"id":2,"action":"click","x":640,"y":360}
{"id":3,"action":"tick","frames":30,"delta_ms":16}
{"id":4,"action":"a11y_tree"}
{"id":5,"action":"repl","code":"currentPage"}
{"id":6,"action":"quit"}
```

`click` coordinates use the engine surface space. `press_key` accepts a
Windows virtual key code and optional modifier flags. `text` sends Unicode
scalar input through the host text-input event. Every non-quit response
includes a saved PNG path and the diagnostics produced since the previous
response. This is a development control surface; external Agent code should
use the typed actions and inspect the returned frame and events.

## macOS arm64 contract test

From the repository root, set `VCPKG_ROOT` to a vcpkg checkout and run:

```sh
git submodule update --init packages/AetherONScripterYuri
cmake -S . -B out/native-host -G Ninja \
  -DCMAKE_BUILD_TYPE=Debug -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DVCPKG_TARGET_TRIPLET=arm64-osx \
  -DAETHERKIRI_RUNTIMES_DEFAULT=OFF -DAETHERKIRI_ENABLE_ONSCRIPTER=ON \
  -DAETHERKIRI_ENABLE_INTERNAL=OFF -DBUILD_TOOLS=OFF \
  -DBUILD_GODOT_EXTENSION=OFF -DBUILD_NATIVE_HOST=ON
cmake --build out/native-host --target aether-native-host-onscripter
ctest --test-dir out/native-host -R '^Native host plays and reopens' \
  --output-on-failure --no-tests=error
```

This test exercises asynchronous startup, RGBA frame delivery, pause and resume,
keyboard input, and reopening within the same process. ONS script movies use
media services installed by the Godot adapter via the KiriKiri integration.
Script movie playback on the preview path still needs validation.

## Native sessions in Godot

The existing **Settings → Graphics & Rendering → Render Pipeline** selector
also selects the session host. The existing renderer, Provider, and save paths
continue to apply. Changes take effect on the next game launch.

| Selection | Session host |
| --- | --- |
| **Automatic Host** | KiriKiri uses the same native session as the Agent host when available. Prerelease builds also use native sessions for other supported runtimes. All other games use the existing Godot session. |
| **Native Host (Preview)** | Explicitly opts into the native session preview. Falls back to the existing Godot session if native support is unavailable. |
| **Godot Host** | Always uses the existing Godot session. |

Existing `Godot Native` settings select **Automatic Host**. Local probes can
force **Native Host (Preview)** with `Native Session` and **Godot Host** with
`Godot`. Launch logs report the session host separately from the renderer.
Regression probes report the host as `host.engine_host`. A future dedicated
**Execution Host** setting can leave Render Pipeline to renderer selection.

| Platform | Session host coverage |
| --- | --- |
| macOS arm64 | CI runs both hosts for ONS, System3, XSystem35 and N2System. |
| Linux x86_64 / arm64 | CI runs both hosts for ONS, System3 and XSystem35. |
| iOS / iPadOS | CI checks the native session implementation and builds the IPA. Playback on a physical device is pending. |
| Android | CI checks the native session implementation and packages the Godot extension in the APK. Playback on a physical device is pending. |

Device playback checks cover launch, input, pause and resume, audio, loading
a save created with the other host, and exit. WA2 needs a retail game pass
for music, voice and audio completion. Minori needs a retail game pass for
music, voice, movies, platform replies and cleanup on exit. The asset-free
Minori test exercises startup failure and session release. The WA2 tests
exercise its fallback UI and the Godot audio adapter.

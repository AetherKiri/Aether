# Working on Aether

Aether runs multiple visual novel engines. Identify the affected platform,
runtime and session host before changing shared behavior. A Godot playback
screen can drive a native session. Check the launch log or `host.engine_host`
in probe results separately from the renderer.

## Find the owner

| Symptom or task | Start here |
| --- | --- |
| Import misses a game or picks the wrong engine | `bridge/game_detection/` and [detection cases](doc/game_detection_parity.md) |
| Correct engine, wrong entry point or unexpected fallback | `ResolveLaunch` in `bridge/native_host/src/launch_router.cpp` |
| Session fails to open, close or reopen | [Native host](bridge/native_host/README.md), provider registration and the selected adapter |
| Script, resource or scene behavior differs in one engine | Its `packages/` checkout and corresponding `bridge/*_runtime/` integration |
| Godot UI, input or presentation | `apps/godot_app/` for scripts and scenes, `bridge/godot_extension/` for native bindings |
| Missing dependency or packaging failure | `build.sh`, the selected platform script in `scripts/`, then the matching workflow in `.github/workflows/` |

Keep detection and routing shared across shells. During the [native host
migration](https://github.com/AetherKiri/Aether/issues/596), keep Godot and
Flutter types in adapters. Preserve the exported symbols, calling conventions
and layouts of the [engine API](abi/include/engine_api.h) and
[Provider v1](abi/include/engine_runtime_provider.h). Keep runtime IDs and
save locations stable when switching hosts.

## Work across checkouts

- Check `git status --short` at the root and inside each affected package.
  Use `git diff --submodule=log` to review pin changes. A parent commit records
  a submodule revision only. Preserve local edits in both worktrees.
- Check [.gitmodules](.gitmodules) and the [build prerequisites](README.md#build)
  before initializing packages. Start with the public build set and add the
  providers needed for the task. Use the documented [checkout overrides](README.md#optional-components)
  for local iteration. Verify which source path CMake actually selected.
- Keep the upstream Ruffle snapshot pristine. Check the
  integration under `bridge/` for overlays and build hooks. For a maintained
  submodule, verify that the intended commit is available to consumers before updating
  its pin.
- Keep private implementations and tests that reveal them in their owning
  repositories. Use synthetic fixtures in public tests. Keep game assets,
  extracted scripts, diagnostic bundles and machine-local paths out of commits.
  Redact private paths and game data from shared logs.

## Choose a focused check

Run from the repository root. Reuse a compatible build directory. Check the
platform, architecture and enabled providers before reusing a CMake cache.

- **Detection or routing.** In a desktop build configured with `ENABLE_TESTS=ON`,
  build and run the detection suite. Adjust the example build directory to match
  the checkout. See [parity checks](doc/game_detection_parity.md#reproduction)
  for import and launch through the app.

  ```sh
  build_dir=out/macos/debug
  cmake --build "$build_dir" --target aether-game-detection-test
  ctest --test-dir "$build_dir/tests/unit-tests/game_detection" --output-on-failure --no-tests=error
  ```

- **Session lifecycle.** Use the [native ONS contract test](bridge/native_host/README.md#macos-arm64-contract-test)
  for shared host changes. Exercise the affected provider too. Check fallback
  and save continuity when touching host selection.
- **App or packaging.** Use `./build.sh --help` to select a platform, e.g.
  `./build.sh macos debug` or `./build.sh android debug --abi=arm64-v8a`.
  Set `AETHERKIRI_ENABLE_INTERNAL=OFF` to check the build without AetherInternal.
- **Playback.** With the Godot extension built, use the [smoke and step probes](doc/development.md#test-profiles-and-probes).
  Pass the local game via `AETHERKIRI_SMOKE_GAME` and a portable profile via
  `AETHERKIRI_TEST_CONFIG`. For existing captures, start with the [diagnostic guide](doc/diagnostics.md).
- **Docs or CI.** Check edited links and examples. For workflow changes, check
  triggers, permissions and required job names. Keep private checkout credentials
  out of untrusted pull request jobs.

Report the commands run, observed result and gaps in coverage. Use the
[verification levels](doc/verified_games.md#verification-levels) when recording
game support. A successful launch covers only the tested startup path.

## Open a pull request

When opening an Aether PR, follow the [PR template](.github/pull_request_template.md),
including when supplying the body through `gh` or the API. List related PRs in
submodule repositories at the top, one full PR URL per line as a Markdown bullet.
If there are none, write `N/A`. Keep the `---` separator and put the description
and verification notes below it. In each related submodule PR body, reference
the Aether PR with `Refs AetherKiri/Aether#<number>`.

## Load specialized workflows only for matching tasks

- [Runtime development](.agents/skills/runtime-development/SKILL.md) for new
  engines, opcode semantics and comparisons against the original engine.
- [KiriKiri compatibility](.agents/skills/fix-aetherkiri-game-compatibility/SKILL.md)
  for a specific KiriKiri game's failure.
- [Cross-repository PRs](.agents/skills/submit-aetherkiri-cross-repo-prs/SKILL.md)
  for coordinated AetherInternal and public changes.

# Aether runtime development

These instructions apply when adding a runtime or changing engine compatibility,
game detection, launch routing or session behavior. Keep the scope of the
investigation proportional to the change.

## Establish the expected behavior

- Pick one observable checkpoint before coding. Record the game or fixture
  version, initial state, inputs and expected result. For a new engine, start
  with the first independently checkable step, such as decoding one resource.
- Cite the source of the expectation in the test, PR or runtime notes. Use an
  original-engine observation, a documented format or a reference implementation
  at a specific revision. A decoder establishes how to read an operand. Its
  effect on the VM needs separate evidence.
- Mark guesses as hypotheses and name the observation that would resolve them.
  If a reference is unavailable, continue with independently testable work
  and describe the remaining gap. A capture from the implementation under test
  can establish a regression baseline only.

## Find the first difference

1. Replay the same inputs from the same state. Compare the earliest failing
   checkpoint to the last passing one. For a wrong title screen, check script
   position, resource selection and layer state before changing rendering.
2. When an unknown instruction blocks verification, report the script, offset
   and opcode where available. Stop that validation run at the gap. Do not
   silently skip instructions, invent success or hardcode a scene to advance.
   Preserve documented production fallback behavior.
3. Run the smallest relevant test or probe, then replay through the next
   checkpoint when possible. Explain any changed reference or tolerance with
   independent evidence. Never rebaseline just to clear a failure.

## Keep the runtime independent of the app shell

Follow the [native host guide](bridge/native_host/README.md) and
[migration plan](https://github.com/AetherKiri/Aether/issues/596).

- Keep script, resource and scene semantics in the runtime. Use
  [Provider v1](abi/include/engine_runtime_provider.h) for new engines and
  preserve the [engine API](abi/include/engine_api.h) ABI.
- Reuse `bridge/game_detection` for shared detection and `bridge/native_host`
  for launch routing and supported native sessions. Keep Godot and Flutter
  types in adapters. Avoid duplicating engine logic in either shell.
- Prefer a standalone test for engine behavior. Exercise the affected adapter
  for presentation, input or platform changes. A Godot probe can drive a native
  session. Check the actual session host (`host.engine_host` in regression
  probes) separately from the renderer.
- For routing or session changes, check the affected runtime/platform pair.
  Where both paths exist, compare native and legacy behavior, including
  fallback and save continuity when relevant.

## Report what was verified

Include the tested runtime, platform, host, reproduction steps, expected and
actual results, and any untested paths. Distinguish build, startup and gameplay
coverage. For unfinished work, leave the first unresolved difference and the
next experiment in the PR or existing runtime notes.

Use synthetic fixtures for public tests. Keep commercial game assets, private
captures, extracted scripts and machine-local paths out of commits and public
reports.

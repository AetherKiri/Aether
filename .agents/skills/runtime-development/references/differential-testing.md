# Compare a reproducible checkpoint

Choose the comparison that answers the question. An original run can establish
expected behavior for a game version. Comparing two Aether hosts checks parity.
An earlier Aether build can expose a regression. Label each result accordingly.

## Reproduce

Match the game revision, locale, save or fresh-start state, settings and input
sequence. Record runtime and host revisions. For a Godot-driven run, use the
[existing probes](../../../../doc/development.md#test-profiles-and-probes)
when applicable. Keep the input sequence portable across shells.

## Localize

- **Wrong title screen.** Check the script position and wait state first.
  Compare the selected resource, decoded dimensions, layer visibility, order
  and opacity. If scene state matches, inspect the submitted frame and then
  presentation. Avoid adjusting coordinates to compensate for an earlier error.
- **Timing drift.** Align on the same event, such as the first input wait.
  For transitions, sample elapsed time from the trigger and compare completion.
  Record any masked regions or tolerances and justify changes independently.
- **Host-dependent failure.** Record the runtime/platform pair, resolved route,
  fallback reason, actual session host (`host.engine_host` in regression probes)
  and renderer separately. A Godot probe can drive a native session. Where both
  paths exist, compare the same inputs on each. For save changes, reopen a copy
  of the save across hosts in both directions where supported.

## Retest

Keep the original expectation fixed during diagnosis. If a reference itself
is wrong, document independent evidence for the correction. Rerun the last
matching step, the failing step and the next reachable checkpoint. If the
first mismatch remains, report downstream observations as provisional.

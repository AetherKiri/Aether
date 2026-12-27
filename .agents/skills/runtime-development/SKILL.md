---
name: runtime-development
description: Use when adding an Aether runtime, investigating script or opcode semantics, fixing in-game UI, settings, input or replay behavior, or comparing engine behavior to the original game or across session hosts. Route individual KiriKiri game fixes to fix-aetherkiri-game-compatibility. Skip unrelated UI, CI, packaging and dependency maintenance.
---

# Develop and verify an Aether runtime

## Start from one observable behavior

1. Read the relevant runtime's local instructions and latest handoff. Check the
   runtime revision, game version and platform before reusing earlier findings.
2. Pick the smallest checkpoint that can settle the question. For a new engine,
   start with one decoded resource or one script step. For a regression,
   reproduce the earliest reported difference from a known initial state.
3. Define the expected result before changing code. Cite an original run,
   format specification or reference implementation at a pinned revision.
   Use the [evidence notes](templates/evidence.md) for disputed or uncertain
   claims. If a reference is missing, label the gap and continue only with
   independently testable work.

Keep each reported symptom in the test plan as more arrive. Record the game
revision, entry path, expected behavior, actual result and remaining gap for
each. Group shared causes only after checking how each edition uses them.

## Trace the first divergence

- Replay identical inputs. Narrow the interval between the last matching
  checkpoint and the first mismatch. See the [comparison guide](references/differential-testing.md)
  for visual, timing and session differences.
- For in-game controls, settings, dialogue, transitions or galleries, use the
  [interaction checks](references/interaction-checks.md). Follow an input
  through hit testing, the state change, the visible or audible result and
  the return path. Include the same screen opened from different parents.
- For an instruction, track decoding and execution separately in the
  [opcode notes](templates/opcodes.md). A correct operand width does not
  establish a layer change, wait or jump.
- At an unknown instruction that blocks verification, stop the validation
  run. Capture the script identifier, offset, opcode and preceding state
  where available. Preserve documented production fallbacks. Never silently
  skip a gap, fake success or hardcode a scene to advance.
- Fix the earliest supported cause. When a hypothesis fails, record what
  ruled it out and choose a test that distinguishes the remaining explanations.

## Validate the change and leave a reproducible result

Use the smallest relevant standalone test first. For integration work,
consult the [native host guide](../../../bridge/native_host/README.md).
Use Provider v1 for new engines, shared detection in `bridge/game_detection`
and routing and supported native sessions in `bridge/native_host`.
Exercise the affected adapter for presentation, input and platform changes.

Replay the failing checkpoint and the next one where available. Report what
built, what started and which interactions matched. State which paths remain
untested. For unfinished work, use the [handoff](templates/progress.md).

Use only the relevant template sections in existing notes, tests or the PR.
Keep the templates blank in this directory. Keep private implementation details,
commercial assets, extracted scripts, captures and local paths out of public
reports and commits. Prefer synthetic fixtures for public regression tests.

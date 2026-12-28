# Check in-game presentation and interaction

Choose the sections that cover the reported behavior. Preserve the input
sequence that first exposed it. For a new runtime, sample each supported
screen and a transition into and out of it before claiming coverage.

## Establish what the original does

- Match the executable, patch, language, aspect ratio and resource packs.
  If multiple IDA Pro MCP instances are available, verify the target module
  for each finding. Trace the caller, state checks and draw or audio operation
  together. Record the revision and evidence location in private notes.
- Compare an original run or the game's own tables, scripts, assets and
  manual against that trace. A different edition can use different resources
  and bindings. Keep unresolved differences explicit. A modal bonus menu,
  dark flashback or second step to reveal controls may be intentional.
- Use an isolated game copy or a read-only resource tree with separate saves.
  Test a fresh profile and a copy of an existing complete save when relevant.
  Verify the selected save directory, precedence, unlock state after reopen
  and preservation of existing saves. Keep originals out of cleanup paths.

## Reconstruct the menu from its resources

1. Inspect the base image alone. Identify controls baked into the background,
   separate state sheets, overlays, masks and tooltips. Draw each part once.
   Compare the same menu opened from the title, story and replay. Check both
   halves of the screen for a leaked story frame or repeated dialogue box.
2. Select the matching resolution and layout table, including alternate
   replay and localized variants. Trace the source rectangle, anchor,
   viewport origin, scroll offset, clipping and host scale. Apply the same
   transform to pixels and hit areas. Test the first, middle and last scroll
   positions on **each** tab. Verify fixed tabs stay fixed, partial rows clip
   and offscreen controls cannot be clicked.
3. Exercise normal, hover, pressed, selected and disabled states with real
   pointer events. Test release outside, keyboard focus and touch equivalents.
   A modal overlay must prevent clicks reaching the screen behind it. Check
   Save, Load, Log and Return independently for each entry path.
4. For a missing slider, distinguish track, fill, thumb and numeric readout.
   Check the atlas cell and the thumb travel after allowing for its width.
   Drag through both endpoints and a midpoint, then leave and re-enter the
   page. Verify that switching tabs removes the previous controls and labels.

## Prove a setting changes the game

Use a repeatable scene. Change one control, observe the effect, then undo it.
Exercise Apply, Cancel, Reset and a new process with the same save directory.
Include a second character, channel or prompt as an unchanged control.

- Measure glyph count at fixed times, automatic advance delay, window
  opacity, transition duration, input binding or prompt routing as applicable.
  For read-only skip, revisit a read line and stop at the first unread one.
  Distinguish dialogue call sites that share a common script helper.
- Map speaker identifiers using the actual voice declarations and filenames.
  Check individual switches, sliders, group presets, mute and master gain
  against a currently playing voice and the next voice. Include an unvoiced
  line, voice cut on advance, overlapping voices and preview cleanup on exit.
  Distinguish commands sent to the host from measured audio output.
- A control may be an on/off pair with a shared volume slider. Follow the
  original design. Document unsupported host actions and use the authored
  disabled state when an option cannot take effect.

## Verify save and unlock behavior

- Compare an empty save folder, a copy of the current player profile and
  any bundled completion save. Record which files the runtime actually read
  or imported, then count unlocked and clickable items separately. Keep the
  original files intact. Check chapter availability before and after the
  script writes progress, returns to the title and starts a new process.
- Make a quick save and a manual save on different lines. Test Quick Load,
  Continue and the slot picker independently. Check the restored script
  position and the next line, including a load of the current line.
- Compare the thumbnail to the original capture source. Use a dark scene
  with a visible message, then a scene with a character and an overlay.
  Check an older save again after reopening the application.
- Check the language of the mounted dialogue, menus, hover help and movies
  separately. A translated launcher or help table does not establish the
  language of the scenario. Test a translated file alongside an original
  file and repeat after restoring a save.

## Inspect intermediate frames

- Trace startup logos, title animation, line reveal and the animated wait
  marker. Check actual font size, wrapping, outline, shadow and text bounds
  in the selected locale, including long lines.
- Capture before, during and after an expression change, pan, fade, location
  card and choice. Check the first frame after dismissal and the next wait.
  Track message text, window, wait marker and scene layers separately.
  Compare explicit hide or clear commands with an ordinary sprite update.
  Look for a final frame drawn under its own entrance animation, stale input
  regions, repeated log windows and a one-frame flash.
- Compare crop, logical sprite bounds, anchor, alpha, color key and draw
  order against the original. Test a later variant over its base image and
  an ordinary opaque image with the same key color. Include rapid advance
  and save/reload near the transition.

## Verify navigation and timing

- Record the parent screen, page, selection, variant and playback state.
  Enter a non-first item on a later page. Advance twice. Test right-click,
  Escape, platform Back, explicit Exit, Title and natural completion separately.
  Check confirmation, cancellation, hidden controls and restored selection.
- Trace the replay exit path separately from the normal quit action, even
  if both use the same button. Check the disabled buttons with pointer input
  and host commands. Verify hold-to-skip stops on release, cancellation,
  focus loss and pointer exit, including a delayed release on a new screen.
- Send a single wheel notch and a burst with an inertial tail. Check text
  reveal, advance, backlog, page scroll, zoom and image changes by mode.
  Verify that key repeat and residual events do not dismiss the next screen.
- For inline history, go back two lines. Compare clicking the text or
  background with the previous, next and voice controls. If the first click
  dismisses history, verify it restores the live line and script position.
  Check that the next click resumes normal reveal or advance.
- Check gallery thumbnails, locked items and background-only resources.
  For music, test selection, play, pause, completion, repeat, volume and exit.
  Count visible items separately from entries in the resource index.
- Pair synthetic regression tests with an input-driven run of the shipped
  host. Record frame intervals during motion, worst frame and minimum
  rolling frame rate, plus runtime frame updates. Keep loading, capture and
  idle measurements separate. Check that static waits stop drawing and
  backgrounding suspends work. Report device and thermal measurements only
  where observed. Cross-compilation establishes build coverage alone.

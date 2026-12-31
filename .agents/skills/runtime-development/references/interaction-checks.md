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
   Start outside the control. Compare a move, press and release within one
   tick with a mouse click after a hover tick. Run both on a static menu
   and a menu that polls a clock. Trace which poll consumes the click and
   verify that real script delays still run for their full duration.
   A modal overlay must prevent clicks reaching the screen behind it. Check
   Save, Load, Log and Return independently for each entry path.
   Leave the pointer over a toolbar button, scroll into history, return and
   press Enter. Compare that with selecting the same button by keyboard.
   Track keyboard focus and pointer hover separately. For a scripted cursor
   move, verify the selected row and its timing on touch devices, where
   there is no OS pointer to warp. Tap another row during the movement.
4. For a missing slider, distinguish track, fill, thumb and numeric readout.
   Check the atlas cell and the thumb travel after allowing for its width.
   Drag through both endpoints and a midpoint, then leave and re-enter the
   page. Verify that switching tabs removes the previous controls and labels.

5. Distinguish a native child edit from a modal form and game-owned art.
   Check its bounds, background brush, text colour, keyboard focus and IME
   against the original. Enter mixed-width text at the legacy byte limit.
   Resize while focused. Commit directly on a game button with both pointer
   edges in one tick. Include a menu that consumes one poll for hover and
   confirm the first press reaches the button. Test blocking input separately.
6. For property sheets, trace the script opcode and each menu entry to the
   window procedure. Compare the registered pages, IDs and disabled styles
   in each release. A palette index can open a dialog in one layout and set
   an unrelated value in another. Test a nested dialog, return to the same
   tab, scroll by dragging a checkbox on a small screen and check that one
   tap triggers only one action. Verify the full form reaches the host with
   its bitmap attached.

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
- Compare a sound instruction inside a timer or movie loop with the Windows
  dispatcher. Count mixer starts per channel, including the same name with
  different case, a forced replay, a fade followed by normal play, an explicit
  stop and a failed open. Check when the original clears its last command.
  A repeated script instruction can leave an existing clip playing.
- Run two exported hosts against separate saves with a shared font cache.
  Keep a font reader open during an update and verify that it can still read
  its original bytes. Publish completed font files by renaming a sibling
  temporary file. Truncating a mapped font can crash a concurrent reader.
- Measure the first audible buffer and the level after the output device is
  recreated. Check zero, the first nonzero step, a midpoint, full scale and
  master mute separately. Preserve fractional gains through fades. Run a
  script sound effect alongside dialogue and check that neither takes over
  the other's channel or releases its wait.
- Start a title voice, enter the story before it finishes and then replay
  the line. Trace which sounds share a channel in the original. Compare
  the host's active players after each change. Deliver the old completion
  after the replacement starts, then finish the new voice at the Auto
  deadline. Check both voice-wait settings and a script-issued stop.
- Compare a disabled voice-cut checkbox across releases with a clip of
  known positive duration. A disabled control can mean the engine always
  cuts the voice. Verify the default behavior on advance, a silent line,
  and an effect issued by the script on the same logical channel.
- Check both slider endpoints against the original gain curve. Drag while
  muted, unmute and restart. During speech, change the music volume and
  the option to lower it. Check the restored level on completion or failure.
  For a shared character row, test locked, first identity and alternate
  identity states for artwork, hit regions, preview audio and saved gain.
- Open the music room with a midrange master volume. Check whether the room
  copies that value or multiplies by it. Drag during playback, change tracks,
  exit, then check the next story track and the saved master value. For a
  movie format toggle, record which file the script actually opened before
  and after restart. Include a fixed filename as a control.
- A control may be an on/off pair with a shared volume slider. Follow the
  original design. Document unsupported host actions and use the authored
  disabled state when an option cannot take effect.

## Verify save and unlock behavior

- Compare an empty save folder, a copy of the current player profile and
  any bundled completion save. Record which files the runtime actually read
  or imported, then count unlocked and clickable items separately. Keep the
  original files intact. Check chapter availability before and after the
  script writes progress, returns to the title and starts a new process.
- Record file discovery, copy, profile loading and visible unlocks separately.
  Remove the source **in the disposable fixture** before a cold restart.
  Reopen the same CG, variant, replay and movie through the title buttons.
  In the packaged app, compare the album group, page and rendered frame
  before opening a still and after returning. Move the pointer to the same
  neutral location for both captures and isolate output by process.
  Report native saves and profiles produced by a runtime playthrough separately.
  Repeat with a backup added after first launch. Check conflicts, repeated
  imports, removal and changed backups without resetting existing options.
- When the supplied save opens no scenes, earn access through a normal route
  in an empty fixture. Test an ending that keeps the room locked as well.
  Revisit after a cold restart. In each open room, test manual exit and a
  complete scripted return separately. Record the room, group, page, hit
  ID and first observed script position for missing resources. Recount
  progress after playback, since a replay can unlock another CG variant.
  Compare that final count with the next cold start.
- Change pages and tabs before entering a replay. Verify the original
  selection, hover state and audio when returning. Exercise a replay with
  a choice, a click wait and a script-owned selector. A disabled item or an
  empty gallery contributes no evidence about playback.
- Repeat Start with a completed profile. A completion award may add a timed
  title sequence or a choice before the first line. Wait for the live Start
  hit region and verify the destination of each branch. Check the displayed
  percentage against the original variant list, divisor and rounding. Include
  bonus variants that can bring the count above the divisor.
- Export an earned profile through the app and compare its restored rooms
  with direct loading. Include opening and ending movies, late character
  tabs and per-character bit flags. Check which route conditions also gate
  gallery items. Verify a gallery-only merge leaves story branches intact.
  Reject a mismatched game, engine, size or digest without touching live data.
- Save before earning an unlock. Load that slot after earning it, then repeat
  with quick load, auto load and return to choice. Check route-local variables,
  global registrations and settings against the original. Some galleries test
  whether a key exists, including zero values and empty strings. Include a
  deleted key and an indexed variable in the regression.
- Make a quick save and a manual save on different lines. Test Quick Load,
  Continue and the slot picker independently. Check the restored script
  position and the next line, including a load of the current line.
  Try Quick Load before the first save, after a manual load and after a
  cold restart. Check the original availability flag and session lifetime.
  Include a stale on-disk quick slot and verify its bytes are preserved.
- Compare the thumbnail to the original capture source. Use a dark scene
  with a visible message, then a scene with a character and an overlay.
  Check an older save again after reopening the application.
- Check the language of the mounted dialogue, menus, hover help and movies
  separately. A translated launcher or help table does not establish the
  language of the scenario. Test a translated file alongside an original
  file and repeat after restoring a save.
- When staging a smaller mobile fixture, compare the mounted overlays with
  the desktop installation. Include extensionless files and short suffixes
  such as `.p` when the engine accepts them. Compare the selected language
  and script position on both devices. A title can still load and respond
  after the localization has accidentally been left out.

## Inspect intermediate frames

- Trace startup logos, title animation, line reveal and the animated wait
  marker. Check actual font size, wrapping, outline, shadow and text bounds
  in the selected locale, including long lines.
- Separate speaker arguments from displayed names before substituting player
  input. Compare the original nameplate atlas, renamed characters and a name
  ending in digits. Check formatted text, line breaks, ruby and literal
  parentheses during reveal, history and load. Count only visible glyphs.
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

- Separate a script deadline from an idle input loop. Move the pointer
  continuously and press keys during the wait. Check the first frame after
  the deadline and a timer-driven menu with no input. A wake-up must not
  consume the wait or freeze a timer on an otherwise stationary screen.
- For a character or map picker, vary each status across its thresholds.
  Check the atlas row and both edges of each cropped meter, hover a different
  character, move outside the mask and revisit a locked entry. Try each slot
  that records previous picks. Verify the selected destination and counters.
  Report injected mask indices and test atlases separately from real pointer
  hits on the original art, including a tap with no prior mouse movement.
- When a script preloads an embedded movie, verify the first visible frame
  occurs at playback. Cancel during preparation, skip after playback starts
  and let it end naturally. Check the next script event and temporary files.
  Confirm multiple advancing frame serials through the shipped decoder.
- Connect an audio sink during route tests. Count missing files, unsupported
  payloads, requests, successful decodes and actual playback separately.
  Check that a missing cue cannot replay a previous speaker, block Auto or
  let a click on a replay hotspot advance the story. Verify acknowledgement
  behavior and that the next valid cue plays.
  Check the first voice command against message submission and repeated BGM
  against the current playhead. Send both completion and failure through
  the real host bridge. A stop request must never count as a successful play.
- Decode representative indexed clips through the final packet and compare
  decoded sample counts with the declared duration. Check offsets around
  loop descriptors, record headers and volume boundaries. Stage external
  tracks and use the application's media service in gallery tests too.
  Measure playback time and mixer peaks above the noise floor. Check that
  quitting during playback releases the final stream on the mixer thread.
- Match indexed translation pairs to their source text and voice identifiers.
  Preserve the original flow, line breaks and timing. Exercise duplicate IDs,
  a changed script edition and a translation with no matching program.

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
  Rebuild test drivers and engine objects together after changing session
  headers. Check actual title input on each target, including the first
  active hit region after the entrance animation. Track decoded movie frames
  and end-of-stream separately from the ability to skip the opening.
  Measure engines separately as well as under concurrent load. Distinguish
  render time from delivery intervals, and record long gaps even when the
  average frame rate meets the target. Keep sensor samples with the run.

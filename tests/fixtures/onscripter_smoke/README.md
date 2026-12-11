# ONScripter smoke fixture

This minimal UTF-8 ONS script paints a white 640 x 480 frame and remains active
long enough for the Godot smoke probe to read the RGBA surface and create an
`ImageTexture`. It has no external assets; the probe supplies AetherKiri's
bundled runtime font.

`touch_save_list` opens the native 16-slot save list in a 16:9 viewport over
the 640 × 480 canvas. Drag up from a visible slot and release. The list should
move without opening a confirmation. Select the newly revealed slot 16 and
confirm. The fixture paints green after slot 16 is saved, including on cold
startup. It paints red if the list closes without creating that save.

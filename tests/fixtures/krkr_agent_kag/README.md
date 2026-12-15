# KiriKiri Agent KAG fixture

This asset-free fixture exercises the native host path. `startup.tjs` creates a
visible KiriKiri `Window`, loads `scenario.ks` with the built-in `KAGParser`,
and advances a page on `onMouseDown`.

Run `krkr-agent-host` with this directory as the game root and pass
`--enable-repl`. `currentPage` starts at `1`; a primary click on the visible
window advances it to `2`.

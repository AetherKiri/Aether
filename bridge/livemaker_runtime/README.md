# LiveMaker 3

Import the folder containing a LiveMaker EXE with an embedded VF archive or a separate VF DAT/EXT archive. The provider opens game data directly. It never starts the Windows executable. Keep loose patch files and local fonts beside the archive. The game project selects the entry script and logical size. Older packages without a project use the standard `ゲームメイン.lsb` entry at 800×600.

The runtime reads a game-local `save.dat` only to initialize a new save bank. Both session hosts use `livemaker/saves/<key>/save.dat` under Aether's writable directory. The key is the first 20 lowercase hex characters of the SHA-256 of the absolute game directory in UTF-8, with forward slashes and no trailing slash. Use Aether's save export and import to transfer progress if you move the game.

Initialize `packages/AetherLiveMaker` before configuring CMake. The package builds a shared .NET 10 NativeAOT library. The provider supplies SDL2 audio and FFmpeg 8 symbols from the target toolchain. Desktop builds stage the library beside the extension. Android uses the arm64 JNI library directory and iOS embeds a separate framework. A standalone desktop host must place the published library beside the binary containing the provider.

For a focused desktop build, set `AETHERKIRI_RUNTIMES_DEFAULT=OFF`, `AETHERKIRI_ENABLE_LIVEMAKER=ON`, `AETHERKIRI_ENABLE_INTERNAL=OFF`, `BUILD_NATIVE_HOST=ON` and `ENABLE_TESTS=ON`. The session test uses synthetic VF and loose resources from the submodule and a temporary writable directory.

```sh
cmake --build "$build_dir" --target aether-game-detection-test livemaker-native-test
ctest --test-dir "$build_dir" -R 'LiveMaker|livemaker-native-session' --output-on-failure --no-tests=error
```

This integration presents the VM's scene through a software compositor. Some transition types use a timed crossfade. Host-specific Windows dialogs, external program launches and Windows translation DLLs are unavailable. An SRL wildcard font entry is honored only if the named font is present in the game folder.

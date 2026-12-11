# RFVP notice sources

The build copies notice files from the exact crates used by the locked RFVP
Cargo build for the selected target. The following upstream files supply
notices missing from the published crates at these versions. Cargo's release
metadata in `.cargo_vcs_info.json` identifies the source revisions.

- dasp_sample 0.11.0 uses the MIT notice from the dasp workspace. [Pinned LICENSE-MIT](https://github.com/RustAudio/dasp/blob/97c3bb9b2363c0b46ac1633858bf1054fd02a980/LICENSE-MIT)
- Kira 0.10.8 uses the MIT notice from the Kira workspace. [Pinned LICENSE-MIT](https://github.com/tesselode/kira/blob/4265b884a5fef398229175979f6236cbd4b6be4b/LICENSE-MIT)
- Symphonia 0.5.5 and its linked subcrates use the workspace MPL notice. [Pinned LICENSE](https://github.com/pdeljanov/Symphonia/blob/6d533f26150953a882a6a111ebd13f0abf7129d5/LICENSE)
- Ultraviolet 0.9.2 declares Apache-2.0 as one of its options. The bundle includes the original manifest and the Apache license text. [Pinned Cargo.toml](https://github.com/termhn/ultraviolet/blob/f7e2726348024cfed552db49ee639d2ad3da05b1/Cargo.toml), [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0.txt)
- The Android build includes ndk 0.8.0, ndk-context 0.1.1, ndk-sys 0.5.0+25.2.9519653, oboe 0.6.1, and oboe-sys 0.6.1. Their pinned Cargo manifests declare Apache-2.0 and are copied alongside its license text. The Oboe system bindings also include C++ sources from the Android Open Source Project.
- zune-inflate 0.2.54 uses the zlib notice from the zune-image workspace. [Pinned LICENSE-ZLIB](https://github.com/etemesi254/zune-image/blob/69502ce83fdfecdd0beefd677e2abb3781b29d98/LICENSE-ZLIB)

RFVP's embedded WMA Pro decoder source identifies LGPL-2.1-or-later code.
The copied license text and the source references in its notice document
the code present in the current static-link build. [GNU LGPL 2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.txt)

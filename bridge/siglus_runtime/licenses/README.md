# Siglus Android Cargo notices

The Android build inventories the target libraries from Cargo's artifact messages. Supplemental notices cover registry archives that omit their upstream license files.

- [codespan-reporting 0.11.1](https://github.com/brendanzab/codespan/tree/fd389a13f5bb6d625b71e2e4694b26e127f393f9)
- [egui 0.28.1 workspace](https://github.com/emilk/egui/tree/abab06867cdbc8966cf1de1e5429a7b7f9126af2). The epaint font notices come from the registry archive's `fonts` directory.
- [kira 0.9.6](https://github.com/tesselode/kira/tree/dfb08d08d065930e9b257203bf11c6d34742f542)
- The `eluna_rs` 0.1.0 registry manifest declares MPL-2.0. The build supplies the standard MPL-2.0 text from the pinned Siglus source.

The shared Symphonia 0.5.5 notices come from RFVP. The build also reuses the checked-in Majiro notices for [gpu-alloc 0.6.0](https://github.com/zakarumych/gpu-alloc/tree/84ca166ba69b95b69f36c2cb3b0160a6c4efa90a), [gpu-descriptor 0.2.4](https://github.com/zakarumych/gpu-descriptor/tree/706689f8be1621bd1bc6da363fca43aa1df11f8c), [gpu-descriptor-types 0.2.0](https://github.com/zakarumych/gpu-descriptor/tree/9f2fb9546591322e7b77ee1e79385e01effd85e4), [naga 0.19.2](https://github.com/gfx-rs/wgpu/tree/61d779d4d67111bcf34f4b3b8b59e0d2dc6147f4), [naga 0.20.0](https://github.com/gfx-rs/wgpu/tree/4521502da69bcf4f92c8350042c268573ef216d4), [ndk-sys 0.5.0](https://github.com/rust-mobile/ndk/tree/f414cabc12211ebcba4edb3da90950967d4a1933), and [profiling 1.0.17](https://github.com/aclysma/profiling/tree/740d74c82212f1f0584cfa5c6d884c5ab5367101). At those revisions the Naga, NDK and profiling license texts and the GPU projects' copyright notices match the existing files.

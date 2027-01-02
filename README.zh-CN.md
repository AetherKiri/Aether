<p align="center">
  <img src="apps/godot_app/assets/icon.png" width="112" alt="Aether 应用图标">
</p>

<h1 align="center">Aether</h1>

<p align="center">
  一个由 Godot 承载、可扩展的多 Runtime 视觉小说平台。<br>
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/AetherKiri/Aether/actions/workflows/build-macos.yml"><img alt="macOS Build" src="https://img.shields.io/github/actions/workflow/status/AetherKiri/Aether/build-macos.yml?branch=main&amp;job=Build%20macOS%20App&amp;label=macOS"></a>
  <a href="https://github.com/AetherKiri/Aether/actions/workflows/build-ios.yml"><img alt="iOS Build" src="https://img.shields.io/github/actions/workflow/status/AetherKiri/Aether/build-ios.yml?branch=main&amp;job=Build%20iOS%20App&amp;label=iOS"></a>
  <a href="https://github.com/AetherKiri/Aether/actions/workflows/build-android.yml"><img alt="Android Build" src="https://img.shields.io/github/actions/workflow/status/AetherKiri/Aether/build-android.yml?branch=main&amp;job=Build%20Android%20App&amp;label=Android"></a>
  <a href="https://github.com/AetherKiri/Aether/actions/workflows/build-linux.yml"><img alt="Linux x86_64 Build" src="https://img.shields.io/github/actions/workflow/status/AetherKiri/Aether/build-linux.yml?branch=main&amp;job=Build%20Linux%20App%20%28x86_64%29&amp;label=Linux%20x86_64"></a>
  <a href="https://github.com/AetherKiri/Aether/blob/main/LICENSE"><img alt="License" src="https://img.shields.io/github/license/AetherKiri/Aether?logo=gnu&label=license"></a>
</p>

## 项目概览

Aether 在一个 Godot 4.7 应用内运行多个视觉小说引擎。统一的
`AetherRuntimePlayer` 通过版本化 Provider ABI 承载各原生 Runtime；Godot 负责
产品面：UI、最终帧显示、输入、设置、导出配置与平台打包。Runtime
Dispatcher 根据每个游戏的标记和能力选择对应引擎。

```text
Godot App Shell
  ├─ AetherFlashPlayer ─────── Ruffle（Flash）
  ├─ AetherTyranoPlayer ────── WebKit / Android WebView（TyranoScript）
  ├─ AetherRenpyNativePlayer ─ Ren’Py 原生 SDK（嵌入视图 / Surface）
  └─ AetherRuntimePlayer
       └─ Runtime Dispatcher
            ├─ KiriRuntime ──────── KiriKiri2 Core / Plugins
            ├─ OnsRuntime ───────── OnscripterYuri
            ├─ SiglusRuntime ────── siglus_rs
            ├─ System4 Runtime ──── xsystem4（AliceSoft）
            ├─ System35 Runtime ─── xsystem35（AliceSoft）
            ├─ System3 Runtime ──── system3-sdl2（AliceSoft System 1–3）
            ├─ EntisGLS Runtime ─── EntisGLS / Cotopha（公开 package）
            ├─ SystemNNN Runtime ─── AetherSystemNNN / Emberfall
            ├─ ShiinaRio Runtime ─── AetherShiinaRio / OpenShiina
            ├─ LiveMaker 3 Runtime ─ AetherLiveMaker / LiveMaker 3 Player
            ├─ N2System Runtime ──── AetherN2System / NitroSharp（实验性 NativeAOT 接入）
            ├─ Artemis Runtime ──── AetherArtemis（运行时 package）
            ├─ CatSystem2 Runtime ─ CatSystem2（私有 package）
            ├─ BGI Runtime ──────── BGI / Ethornell（私有 package）
            ├─ ADVHD Runtime ────── ADV Player HD / WillPlus（私有 package）
            ├─ SoftPal Runtime ──── SoftPal（私有 package）
            ├─ Escude Runtime ───── Escu:de / ACPX（私有 package）
            ├─ SystemC Runtime ──── CandySoft / Interheart（私有 package）
            └─ YU-RIS Runtime ───── YU-RIS（私有 package）
```

默认产品渲染链路是 **Godot Native**：引擎帧通过 Godot 持有的
`RenderingDevice` 资源输出。**GPU Bridge** 是显式可选的兼容/对照后端，
用于导入外部原生 GPU render target；**Debug CPU** 仅作诊断 fallback。

## 亮点

- 唯一稳定的 `AetherRuntimePlayer` 与版本化 Provider ABI，接入当前及后续
  Runtime。
- C++17 KiriKiri2 引擎核心（视觉、音频、存储、VM、插件），以
  [`AetherKrkr`](https://github.com/AetherKiri/AetherKrkr) submodule 接入。
- 集成 OnscripterYuri，Godot 的鼠标/触摸/键盘输入会映射回 ONS 事件。
- 通过可选私包原生支持 ADV Player HD（AdvHD / WillPlus），为兼容游戏提供
  剧情推进、存读档、历史记录、设置、EXTRA、CG 鉴赏与场景回想。
  存档与设置保存在游戏目录下的 `savedata/`，首次启动自动迁移已有的 Aether 存档。
- 独立的 C++17 YU-RIS Runtime，通过私有 package 接入，支持源码项目和编译后的 YBN 游戏。
  存档保存在各游戏的 `savedata/` 目录；旧版应用目录中的独立存档会自动迁移，
  不覆盖已有本地存档。游戏目录只读时使用按游戏隔离的应用存储。
- 通过可选私包支持 Escu:de / ACPX，复用统一原生宿主和游戏目录 Lua 资源接口。
- 通过私包支持 SystemC ACT/SPT，复用 E-mote SDK，保留原版 UI，存档写入游戏目录的
  `savedata/`，支持选择肢、回看、
  视频、鉴赏和通关后附加篇章。参见[支持范围与验证方法](doc/systemc_runtime.md)。
- 通过公开 EntisGLS / Cotopha Runtime 在桌面端运行传统 CSX 脚本并读取 NOA
  资源，存档位于游戏目录的 `savedata/`。参见
  [接入范围与验证说明](https://github.com/AetherKiri/AetherEntisGLS/blob/aether/aether_runtime/README.md)。
- SystemNNN 游戏通过 `spt/sys.spt` 识别。Android 直接使用 Emberfall 播放器，桌面原生宿主调用同一套 C++ 引擎，PC 槽位保存在每款游戏自己的 `sav/`。见[接入与操作说明](bridge/systemnnn_runtime/README.md)。
- ShiinaRio（椎名里緒）游戏通过公开 [AetherShiinaRio](https://github.com/AetherKiri/AetherShiinaRio) submodule 接入 OpenShiina C++20 核心，依据 `WARC 1.0`–`1.7` `.war` 归档和引擎 INI 标识识别。见[接入说明](bridge/shiinario_runtime/README.md)。
- LiveMaker 3 通过 [AetherLiveMaker](https://github.com/AetherKiri/AetherLiveMaker) 运行。导入包含游戏 EXE 或独立 VF 资源包的目录。目录中的脚本和表格优先于包内资源。首次启动时只读导入原版 `save.dat`，后续写入 Aether 的独立存档目录。
- 通过公开 [AetherN2System](https://github.com/AetherKiri/AetherN2System) submodule 实验性接入桌面、Android 和 iOS 的 NitroSharp / N2System 运行时，提供游戏目录识别、进程内 NativeAOT 宿主、普通及压缩 NPA 归档读取，以及早期 NPS/PAK 安装格式兼容。打包包含文字、音频和视频所需的原生依赖。Android 已完成真机启动与渲染验证；iOS 仅完成编译验证，尚未进行真机运行测试。持久化存读档可恢复脚本执行、对话、场景及媒体状态，优先写入游戏目录的 `savedata/AetherN2System/` 并按游戏和配置隔离，目录不可写时回退到应用存储；已有应用存档会迁入且不覆盖本地存档。支持公共设置、缩略图及原作存档菜单的说明文件。旧版游戏可使用触摸和键盘操作的存读档菜单，F5/F9 用于快速存档和读档；存档采用 Aether 自有格式。部分旧版系统菜单操作尚未实现，具体游戏兼容性仍在完善。Web 尚未支持。
- 覆盖 macOS、iOS/iPadOS、Android、Web 与 Linux 的导出配置。
- 独立的 Flash 分类，使用原生 Ruffle 播放，支持声音、键鼠、触摸以及视觉小说的虚拟按钮。
- 通过内置 xsystem35 原生运行 AliceSoft System 3.5/3.9 游戏，支持 ALD 目录导入、中日文和可选虚拟按键。参见[原生宿主与游戏测试范围](bridge/xsystem35_runtime/README.md)。
- 通过内置 system3-sdl2 原生运行 AliceSoft System 1–3 DAT 游戏，沿用汉化包游戏 ID、UTF-8 编码与字体配置，日文版默认 Shift-JIS，虚拟按键默认关闭。参见[原生宿主与验证范围](bridge/system3_runtime/README.md)。
- 通过内置 xsystem4 原生运行 AliceSoft System 4 游戏，支持目录导入、中日文字体、音频、视频和可选虚拟按键。参见[原生宿主与验证范围](bridge/xsystem4_runtime/README.md)。
- macOS、iOS/iPadOS 和 Android 原型支持从视觉小说库运行 TyranoScript 网页项目，提供独立存档和虚拟按键。
  支持范围与验证方法见 [接入说明](bridge/tyrano_runtime/README.md)。
- 渲染后端可运行时切换并持久化设置。
- macOS、iOS/iPadOS、Android 与 Linux 支持 Ren’Py 6、7、8 原生播放，复用 Aether
  窗口，存档保存在游戏目录的 `savedata/`，首次启动自动迁移旧版 Aether 存档，
  游戏目录只读时回退到独立的应用存储。虚拟按键默认关闭。见 [原生宿主与验证说明](bridge/renpy_runtime/README.md)。
  默认自动选择版本，也可在游戏详情里手动指定。Ren’Py 8 支持读取游戏根目录 `environment.txt` 中的 `LCHH_RENPY_PATCH_SEARCHPATH`，
  优先加载声明的汉化补丁目录及其中的 RPA 包。
- 内置多语言 KAG3 Demo，可从游戏库直接游玩，也可由玩家删除。
- 提供 smoke、渲染、交互、性能与手动复现 probe 脚本。
- 已验证游戏清单见 [`doc/verified_games.zh-CN.md`](doc/verified_games.zh-CN.md)。

iOS 和 macOS 的 Release 分发构建中，Minori 运行时需要有效的 30 天咖啡权益。
KiriKiri、WHITE ALBUM2（Leaf TtT / WA2）、ONScripterYuri、Artemis、CatSystem2、
SoftPal、ADV Player HD 和 YU-RIS 已普遍开放。
Debug 构建及 Android/Linux 发布构建不执行该咖啡限制。

## 引擎原版仓库

Aether 使用了以下引擎 fork。表中分别提供 Aether 接入仓库和原版上游项目的链接。

| 引擎 | Aether fork | 原版仓库 |
| --- | --- | --- |
| OnscripterYuri | [AetherKiri/OnscripterYuri](https://github.com/AetherKiri/AetherONScripterYuri) | [YuriSizuku/OnscripterYuri](https://github.com/YuriSizuku/OnscripterYuri) |
| Siglus | [AetherKiri/AetherSiglus](https://github.com/AetherKiri/AetherSiglus) | [xmoezzz/siglus_rs](https://github.com/xmoezzz/siglus_rs) |
| MAGES / impacto | [AetherKiri/AetherMAGES](https://github.com/AetherKiri/AetherMAGES) | [CommitteeOfZero/impacto](https://github.com/CommitteeOfZero/impacto) |
| CMVS | [AetherKiri/AetherCMVS](https://github.com/AetherKiri/AetherCMVS) | [Shizuku-in/cmvs-rs](https://github.com/Shizuku-in/cmvs-rs) |
| AliceSoft System 4 | [AetherKiri/xsystem4](https://github.com/AetherKiri/AetherSystem4) | [nunuhara/xsystem4](https://github.com/nunuhara/xsystem4) |
| AliceSoft System 3.5 / 3.9 | [AetherKiri/xsystem35-sdl2](https://github.com/AetherKiri/AetherSystem35) | [kichikuou/xsystem35-sdl2](https://github.com/kichikuou/xsystem35-sdl2) |
| AliceSoft System 1–3 | [AetherKiri/system3-sdl2](https://github.com/AetherKiri/AetherSystem3) | [kichikuou/system3-sdl2](https://github.com/kichikuou/system3-sdl2) |
| EntisGLS / Cotopha | [AetherKiri/EntisGLS-SDL3](https://github.com/AetherKiri/AetherEntisGLS) | [nL6DHZc3RhMnC/EntisGLS-SDL3](https://github.com/nL6DHZc3RhMnC/EntisGLS-SDL3) |
| SystemNNN / Emberfall | [AetherKiri/AetherSystemNNN](https://github.com/AetherKiri/AetherSystemNNN) | [PorisRora/SystemNNN-Emberfall](https://github.com/PorisRora/SystemNNN-Emberfall) |
| ShiinaRio / OpenShiina | [AetherKiri/AetherShiinaRio](https://github.com/AetherKiri/AetherShiinaRio) | [kagaminehaku/OpenShiina](https://github.com/kagaminehaku/OpenShiina) |
| LiveMaker 3 | [AetherKiri/AetherLiveMaker](https://github.com/AetherKiri/AetherLiveMaker) | [Tabing010102/livemaker_player](https://github.com/Tabing010102/livemaker_player) |
| N2System / NitroSharp | [AetherKiri/AetherN2System](https://github.com/AetherKiri/AetherN2System) | [CommitteeOfZero/nitrosharp](https://github.com/CommitteeOfZero/nitrosharp) |

## Flash 播放

macOS、Linux 和 Android 可在 Flash 分类中导入 `.swf` 文件或文件夹，
保留嵌套目录，也可以搜索目录内的 SWF。iOS 可通过“文件”App 将文件或
文件夹复制到 **我的 iPhone/iPad → Aether → Flash**，回到应用后刷新。
播放时隐藏顶部栏，点击菜单时显示返回与刷新；展开虚拟按键后再次隐藏顶部栏。
播放器支持与视觉小说相同的虚拟键盘和鼠标按钮，虚拟摇杆使用方向键。
SWF 引用的本地相对路径资源从其所在目录读取，SharedObject 存档会跨会话保存。

播放兼容性取决于 Ruffle。目前的原生接入支持本地内容，暂不支持浏览器脚本、
远程资源下载和 Web 导出中的 Flash 播放。

## 平台支持

| 平台 | 最低要求 | 产品包 |
| --- | --- | --- |
| macOS | macOS 13.0（Ventura） | App Store（Apple Silicon） |
| iOS / iPadOS | iOS / iPadOS 16.0，`arm64` 真机 | App Store；另有模拟器开发构建 |
| Android | Android 8.0（API 26），`arm64-v8a` | GitHub Release APK |
| Web | 支持 wasm SIMD + threads、`SharedArrayBuffer`、COOP/COEP 的浏览器 | 实验性自托管导出，暂停维护 |
| Linux | `x86_64` | GitHub Release 归档包；也可通过 `./build.sh linux release` 自行编译 |
| Windows | 自行编译 | 本地编译 native 目标 |

## 仓库结构

| 区域 | 路径 | 用途 |
| --- | --- | --- |
| 产品 | `apps/godot_app/` | Godot 项目：场景、设置 UI、游戏库、导出配置。 |
| ABI | `abi/` | 宿主层驱动 C++ 引擎的稳定 C ABI。 |
| 胶水 | `bridge/godot_extension/` | GDExtension 宿主入口。 |
| | `bridge/krkr2_runtime/` | KiriKiri2 集成胶水（legacy 引擎实现、host hooks）。 |
| | `bridge/onscripter_runtime/` | OnscripterYuri 无窗口宿主、帧读取、输入桥接。 |
| | `bridge/siglus_runtime/` | Siglus provider 与应用到 pristine `siglus_rs` 的构建期 overlay。 |
| | `bridge/flash_runtime/` | Ruffle 静态库与原生画面、输入、音频桥接。 |
| | `bridge/entisgls_runtime/` | 公开 EntisGLS / Cotopha provider 的构建接入。 |
| | `bridge/livemaker_runtime/` | LiveMaker 3 Provider、音频设备与 FFmpeg 接入。 |
| | `bridge/n2system_runtime/` | 实验性 N2System provider 与桌面、移动端 NativeAOT 宿主桥接。 |
| 引擎 | `packages/AetherKrkr/` | KiriKiri2 引擎运行时 submodule。 |
| | `packages/AetherONScripterYuri/` | 公开 OnscripterYuri submodule。 |
| | `packages/AetherSiglus/` | 公开 siglus_rs submodule（保持只读）。 |
| | `packages/ruffle/` | 固定版本的上游 Flash runtime submodule（保持只读）。 |
| | `packages/AetherInternal/` | 可选私有运行时（含 Escude、SystemC）及 E-mote/Live2D 支持；公开构建不依赖它。 |
| | `packages/AetherNeXAS/` | 可选私有原生 NeXAS 运行时 submodule。 |
| | `packages/AetherSoftPal/` | 可选私有原生 SoftPal 运行时 submodule。 |
| | `packages/AetherEntisGLS/` | 公开 EntisGLS / Cotopha 运行时 submodule 及 provider。 |
| | `packages/AetherLiveMaker/` | 公开 LiveMaker 3 运行时与 NativeAOT 宿主。 |
| | `packages/AetherN2System/` | 公开 NitroSharp / N2System 运行时 submodule。 |
| 支撑 | `demos/aetherkiri-kag3/` | 内置 KAG3 Demo 源码。 |
| | `tests/` | 单元测试、fixture 与可移植 probe profile。 |
| | `tools/` | 开发与兼容工具（xp3 归档工具等）。 |
| 文档 | `doc/` | 开发指南、诊断、插件说明、已验证游戏、发布指南。 |

## 快速开始

### 环境要求

| 工具 | 用途 | 说明 |
| --- | --- | --- |
| CMake 3.28+、Ninja | 所有构建 | |
| NASM | 原生 FFmpeg | |
| vcpkg | 所有构建 | `.devtools/vcpkg` 或 `VCPKG_ROOT` |
| Godot 4.7 | 导出 | `/Applications/Godot.app` 或 `GODOT_BIN=/path/to/Godot` |
| 最新 stable Rust（rustup） | Flash、Siglus、Minori | `rustup update stable`；原生运行时统一使用 `RUSTUP_TOOLCHAIN=stable` |
| .NET 10+ SDK | N2System 与 LiveMaker NativeAOT 宿主 | 启用任一运行时都需要 .NET SDK 及目标平台的原生编译工具链 |
| Java 17+ | Flash 内建类 | `java` 需在 PATH 中；macOS 可用 `brew install openjdk@17`，再将其 `bin` 目录加入 PATH |
| Xcode | macOS / iOS | 标签发布的 iOS 构建需要 iOS 26 SDK |
| Android SDK/NDK | Android | NDK `28.1.13356709`；`ANDROID_HOME` 或 `$HOME/Library/Android/sdk` |
| Emscripten（emsdk） | Web | `emcc`/`em++`/`emar` 在 PATH；Godot dlink 模板（`web_dlink_*.zip`） |
| Node.js + npm | Web dev server | TypeScript/Vite |
| E-mote SDK | 私有 E-mote 构建 | `packages/AetherInternal/tools/install_emote_sdk.sh` |

### 构建

[单引擎构建示例、子模块清单和可选能力开关](doc/runtime_dependencies.md)。

```bash
git submodule update --init \
  packages/AetherUnzip packages/AetherKrkr packages/AetherArtemis packages/AetherONScripterYuri \
  packages/AetherMAGES packages/AetherCMVS packages/AetherEntisGLS packages/AetherShiinaRio \
  packages/AetherSystem3 packages/AetherSystem35 packages/AetherSystem4 packages/AetherSystemNNN \
  packages/AetherSiglus packages/AetherMinori packages/ruffle \
  packages/AetherN2System packages/ReMajiro packages/AetherLiveMaker
./build.sh macos debug        # 或：macos release / ios debug --simulator /
                               # ios release / android debug --abi=arm64-v8a /
                               # web debug / linux release
```

这些公开 runtime submodule 用于默认构建（引擎仓是 configure
硬依赖；Siglus 与 Minori 在无 Rust 工具链时会优雅降级，但检出必须存在；
Flash 需要最新 stable Rust 和 Java）。设置 `AETHERKIRI_ENABLE_FLASH=OFF`
可构建不包含 Flash 播放的版本。
`AetherInternal`、`AetherELIQ`、`AetherNeXAS`、`AetherSoftPal`、`tjs2Decompiler` 与 `rfvp` 为可选——见
[可选组件](#可选组件)。

macOS 和 Android arm64 默认启用 `ReMajiro`，它在 `.gitmodules` 中使用 SSH 地址。没有 SSH 凭据时，可以使用与 GitHub 托管 runner 相同的 HTTPS 映射。

```bash
git config --global url."https://github.com/".insteadOf git@github.com:
```

如果从引擎 submodule 改名前的 checkout 升级，先保存这些 submodule 里的本地修改，再用 `git submodule deinit` 取消初始化旧路径，然后更新 Aether。更新后运行 `git submodule sync --recursive`，并在新路径初始化需要的引擎。如果原构建目录还缓存着旧路径，请使用新的 CMake 构建目录。

脚本会构建 native engine 与 Godot host library，将产物放到
`apps/godot_app/bin/`，并在 Godot 可用时运行对应的导出 preset。Linux 导出
会把所需的 vcpkg 共享库放在可执行文件旁边。

执行 `git submodule update --init packages/AetherLiveMaker` 后，默认原生构建会从 `aether` 分支固定的提交编译 LiveMaker。CMake 选项 `AETHERKIRI_ENABLE_LIVEMAKER` 可单独控制此运行时，`AETHERKIRI_LIVEMAKER_DIR` 可指定本地源码目录。Web 构建不支持 NativeAOT。

N2System submodule 固定到其 `aether` 接入分支上的提交。N2System 在支持的桌面、Android ARM64 和 iOS 构建中遵循 `AETHERKIRI_RUNTIMES_DEFAULT`，默认启用；Web 默认禁用。可用 `git submodule update --init --recursive packages/AetherN2System` 单独初始化其源码，并在 CMake 中设置 `AETHERKIRI_ENABLE_N2SYSTEM=OFF` 关闭此运行时及其 .NET 构建依赖。

### 可选组件

- **Android 版 RFVP** 已纳入 arm64-v8a 的 CI 构建。运行 `./build.sh android release` 前，先用 `git submodule update --init packages/rfvp` 检出源码，构建脚本会自动启用该运行时。可设置 `AETHERKIRI_ENABLE_RFVP=OFF` 关闭。详见 [RFVP 构建说明](bridge/rfvp_runtime/README.md#build)。

- **私有 package**——拥有完整 E-mote 与原生 Live2D 实现权限的维护者，可在
  构建前启用：

  ```bash
  git submodule update --init packages/AetherInternal
  packages/AetherInternal/tools/install_emote_sdk.sh
  ```

  CMake 检测到 package 后自动启用；package/API 版本不一致时直接停止配置，
  不会静默产出不兼容组合。可信的 `Build` workflow 运行使用 `AETHERSECRET`
  只读 SSH 密钥；fork 与 Dependabot 运行走公开 fallback。可用
  `-DAETHERKIRI_ENABLE_INTERNAL=OFF` 显式验证公开 fallback。

- **NeXAS 运行时** 随正式原生发行版构建。导入游戏数据目录后，Aether 会用运行时识别游戏。维护者可用 `git submodule update --init packages/AetherNeXAS` 检出指定版本，或用 `AETHERKIRI_NEXAS_DIR` 指定本地仓库。影片依赖 KiriKiri 的共享播放器。公开源码构建可设 `AETHERKIRI_ENABLE_NEXAS=OFF`。可信 CI 使用只读的 `AETHER_NEXAS_DEPLOY_KEY`，并在上传前检查安装包内的原生程序。

- **Luca 运行时** 使用 `./build.sh` 构建原生版本时，默认检测 `packages/AetherLuca` 或 `AETHERKIRI_LUCA_DIR` 指定的目录。设置 `AETHERKIRI_WITH_INTERNAL=false` 可跳过自动检测，设置 `AETHERKIRI_ENABLE_LUCA=OFF` 可关闭该运行时。直接使用 CMake 时需用 `-DAETHERKIRI_ENABLE_LUCA=ON` 启用。请将原版 EXE 和完整的 `files` 或 `base/files` 目录保存在一起。实验性运行时会读取 EXE 中的资源包声明，不执行 EXE。正常游玩时请将启动脚本留空，指定脚本会进入诊断模式。另见[存档迁移](doc/game_save_transfer.md#lucasystem)和[验证范围](doc/runtime_regression.md#lucasystem)。

- **QLIE 运行时**——有私仓读取权限的维护者可用
  `git submodule update --init packages/AetherELIQ` 初始化固定版本。启用默认运行时时，
  CMake 在原生目标上检测到该包后会自动启用 QLIE。用 `AETHERKIRI_ELIQ_DIR`
  指定本地检出，或用 `AETHERKIRI_ENABLE_QLIE=OFF` 禁用该运行时。

- **SoftPal 运行时**——有私仓权限的维护者在原生构建前检出固定版本：

  ```bash
  git submodule update --init packages/AetherSoftPal
  ```

  `build.sh` 检测到检出后自动启用；设置
  `AETHERKIRI_ENABLE_SOFTPAL_RUNTIME=OFF` 可验证禁用后的构建。可信 CI 使用
  只读 `AETHER_SOFTPAL_DEPLOY_KEY` 密钥检出固定提交并编译 provider；fork 与
  Dependabot 构建保持禁用。

- **Runtime 检出覆盖**——每个 submodule 都接受本地检出路径，便于引擎侧热
  迭代而无需提交 gitlink：`AETHERKIRI_KRKR_DIR`、
  `AETHERKIRI_ONSCRIPTERYURI_DIR`、`AETHERKIRI_SIGLUS_DIR`、
  `AETHERKIRI_MINORI_DIR`、`AETHERKIRI_RFVP_DIR`、`AETHERKIRI_INTERNAL_DIR`、
  `AETHERKIRI_SOFTPAL_DIR`、`AETHERKIRI_N2SYSTEM_DIR`。

- **TJS2 分析辅助**——`git submodule update --init packages/tjs2Decompiler`
  （见 [development.zh-CN.md](doc/development.zh-CN.md#编译后-tjs2-分析)）。

- **Linux 引导**——Linux 环境为项目本地，所有工具下载保留在
  `.aetherkiri-cache/`（可用 `AETHERKIRI_CACHE_DIR` 覆盖）：

  ```bash
  ./tools/setup_linux.sh
  ```

## 运行

### macOS

```bash
./build.sh macos release
open out/godot/macos/release/Aether.app
```

Debug 构建可从终端启动查看日志，也可仅为当次运行传入本地测试游戏：

```bash
AETHERKIRI_GAME_PATH="/path/to/game" \
  out/godot/macos/debug/Aether.app/Contents/MacOS/Aether
```

### iOS / iPadOS

```bash
./build.sh ios debug --simulator     # 模拟器
./build.sh ios release               # 真机（Xcode 工程位于 out/godot/ios/release/）
```

真机构建用 Xcode 安装，或命令行：

```bash
xcodebuild -project out/godot/ios/release/Aether.xcodeproj \
  -scheme Aether -configuration Release \
  -destination 'generic/platform=iOS' -allowProvisioningUpdates build
xcrun devicectl device install app --device <id> <path>/Aether.app
```

通过“文件”App 将游戏复制到
`我的 iPhone/iPad → Aether → Games`，回到应用后点击刷新。

### Android

```bash
./build.sh android debug --abi=arm64-v8a
adb install -r out/godot/android/debug/Aether-debug.apk
adb shell am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p com.aetherkiri.aether.debug
```

Aether Debug（`com.aetherkiri.aether.debug`）可与正式版 Aether（`org.github.krkr2.aetherkiri`）共存。两个应用的私有文件和目录授权相互独立，但选择同一个游戏目录时仍可能共用游戏存档。切换版本前请先备份存档。

Android 构建默认移除打包库中运行时不需要的原生符号，Debug 构建也如此。完整符号保留在 `out/android/arm64-v8a/debug` 中，可用于原生调试和崩溃符号化。如需将完整符号一同打入 Debug 包，请运行 `KEEP_ANDROID_DEBUG_SYMBOLS=1 ./build.sh android debug`。

Release APK（`out/godot/android/release/Aether-release.apk`）在配置发布
keystore 前保持未签名——分发前请用 `apksigner` 签名。

### Web

```bash
source /path/to/emsdk/emsdk_env.sh
./build.sh web debug
npm install && npm run web:dev:debug   # 附带所需的 COOP/COEP 头
```

导出产物位于 `out/godot/web/<debug|release>/index.html`。云端部署通过浏览器
文件/目录选择器导入游戏，以按需 Range 读取挂载授权文件；存档持久化到当前
站点的 IndexedDB `/userfs`。仅限本地开发时，Vite 可通过
`AETHERKIRI_GAME_ROOT` 暴露只读测试游戏根（见
[development.zh-CN.md](doc/development.zh-CN.md)）。

## 渲染后端

| 后端 | 作用 |
| --- | --- |
| Godot Native | 默认产品链路——Godot 持有的 GPU 渲染。 |
| GPU Bridge | 可选后端，用于外部 GPU render target（兼容、对照）。 |
| Debug CPU | RGBA readback/upload fallback，仅用于诊断。 |

设置页会持久化所选后端；游戏会话中切换会提示需重启当前会话，因为渲染资源
必须重建。

## Runtime 说明

- **ONScripter 游戏**按标记文件识别（`0.txt`、`00.txt`、`nscript.dat`、
  `nscr_sec.dat`、`nscript.___`、`onscript.nt2`、`onscript.nt3`）。存档写入
  游戏的 `savedata/` 目录，应用更新后依然保留；默认脚本编码与上游一致
  （GBK），可用 `AETHERKIRI_ONS_ENCODING=gbk|sjis|utf8` 覆盖。ONS 的
  `mpegplay`/`avi`/`movie` 命令共用 Aether 的 FFmpeg 媒体管线。集成
  授权与许可记录见[上游 issue #75](https://github.com/YuriSizuku/OnscripterYuri/issues/75)。
- **CMVS 游戏**的剧情存档、系统进度、设置与字体偏好保存在游戏目录的
  `savedata/` 中。已有 Aether 存档会在首次启动时迁入，不覆盖本地文件；
  游戏目录只读时继续使用按游戏隔离的应用存储。
- **内置 Demo**——多语言 Aether KAG3 Demo 随应用包分发，首次启动时
  自动加入游戏库，与导入游戏走完全相同的流程。删除时会一并清理可写副本与
  存档。源码：[`demos/aetherkiri-kag3/`](demos/aetherkiri-kag3/)。

## 游戏目录 Lua 扩展

BGI、YU-RIS、ADVHD、SoftPal、CatSystem2、Escude、SystemC 和 EntisGLS
共用同一套 `aether` Lua 接口。
将 UTF-8 编码的 `aether.lua` 放在游戏根目录，每次启动游戏时执行一次，准备
资源覆盖。已支持的汉化包会自动加载；Lua 用于自定义补丁的兜底。
资源优先级为：**Lua 显式注册的资源 → 原生汉化资源 → 原游戏资源**。

```lua
assert(aether.api_version == 1)
if aether.exists("translation") then
    aether.mount_dir("translation")
    -- 仅在引擎支持且汉化脚本需要时设置编码。
    -- EntisGLS CSX 保留原生 Unicode 格式。
end
```

挂载文件必须符合目标引擎的资源名称和格式。文件读取、解压、转码、字体选择、
各引擎差异、执行限制及完整示例见
[中文 Lua 接口文档](bridge/game_hooks/README.zh-CN.md)（[English](bridge/game_hooks/README.md)）。

## 测试与 Probe

```bash
AETHERKIRI_SMOKE_GAME="/path/to/game" \
  /Applications/Godot.app/Contents/MacOS/Godot --headless \
  --path apps/godot_app --script res://scripts/smoke_test.gd
```

Probe 配置（`AETHERKIRI_TEST_CONFIG`）、渲染/交互/性能 probe、profile 字段
与验收清单见
[development.zh-CN.md](doc/development.zh-CN.md#测试-profile-和-probe)。仓库
还提供最小 ONS fixture（`tests/fixtures/onscripter_smoke`）与 ONS 电影命令
fixture（`tests/fixtures/onscripter_movie_smoke/video.avi`）。

## 发布

SemVer 标签触发 `Release` workflow：App Store 签名、上传 App Store
Connect 与 GitHub Release。所需仓库 secrets 与商店打包流程见
[doc/release.zh-CN.md](doc/release.zh-CN.md)。

## 文档

| 文档 | 内容 |
| --- | --- |
| [游戏目录 Lua 接口](bridge/game_hooks/README.zh-CN.md) · [English](bridge/game_hooks/README.md) | 统一资源接口、原生汉化优先级、编码、字体与示例。 |
| [`doc/development.zh-CN.md`](doc/development.zh-CN.md) | 开发指南：架构、文件作用、构建、测试、probe、调试。 |
| [`doc/diagnostics.zh-CN.md`](doc/diagnostics.zh-CN.md) | 应用内调试、一条命令采集、证据优先调查。 |
| [`doc/krkr2_plugins.md`](doc/krkr2_plugins.md) | KiriKiri2 插件说明。 |
| [`doc/verified_games.zh-CN.md`](doc/verified_games.zh-CN.md) | 已手动验证的游戏清单。 |
| [`doc/release.zh-CN.md`](doc/release.zh-CN.md) | 标签发布与 App Store 签名指南。 |
| [`tools/README.md`](tools/README.md) | 工具说明。 |

## 许可证

Aether 以 GPL-3.0-or-later 分发（`LICENSE`）；第三方授权声明保留在
`THIRD_PARTY_LICENSES.md`。Apple App Store 分发相关的有限额外许可见
`COPYING.iOS`：仅供 Aether 官方 iOS/macOS 版本或版权持有人书面授权的发布者
使用；第三方分支及衍生 App 不得援引，该许可不代表其他版权持有人授予上游或
第三方材料的权利，也不撤销 GPL 已授予的权利。

Aether 应用图标的使用权限见
[Aether-Branding 版权声明](https://github.com/AetherKiri/Aether-Branding/blob/main/COPYRIGHT.md)。

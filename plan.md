# AetherLuca 原生运行时

目标是用独立的 C++17 引擎首先运行 Summer Pockets REFLECTION BLUE，再验证 Harmonia、AIR、Kanon 和 LOOPERS。私有包拥有按实例隔离的资源、脚本、场景和播放状态。Aether 通过 Provider v1 C ABI 负责探测、输入和帧呈现。公开构建默认关闭 Luca。

## 任务与验收

- [x] P0a 从 main 新建分支和独立的私有库，版本管理计划与规范。
- [x] P0b 用 CMake 和可选 vcpkg 工具链构建静态核心、C API 和 Provider。测试创建、失败释放、重开和多实例。验证关闭开关、仅 Luca 无 KRKR2、Native Host 和 Godot 扩展链接。
- [ ] P1a PAK 按名称及 ID 惰性读取、补丁优先级、缓存预算。验证截断、越界、4 GiB 以上位置和重复访问。
- [ ] P1b 识别安装根与 base，校验 PAK 和脚本。联测 N2System 反例、库导入和启动选择。
- [ ] P1c CZ0–4、LZW、调色板、差分、表情合成、字体。逐像素检查原创样本和解压限制。
- [ ] P2 针对各游戏指令表实现字节码、表达式、变量、调用栈、消息、选项和等待。无界面工具验证 60 Hz 轨迹、分支和未知指令位置。
- [ ] P3 RGBA8888 分层混合、移动缩放转场、位图和 FreeType 多语言排版、对话框及输入。宿主内验证真实首帧、对话、选择、暂停恢复、重开和触摸。
- [ ] P4 BGM、语音、音效、WebM/VP9、MVT。验证音量、循环、淡变、同步、跳过和结束回调。
- [ ] P5 菜单、设置、版本化存读档、快速存取、历史、回滚、已读、自动、快进与鉴赏。验证跨会话恢复及损坏存档。
- [ ] P6 在 macOS、Windows、Linux、Android、iOS 分别构建与实机验证。记录冷启动、内存、解码、帧时间和长时间运行结果。

## 进度、问题与提交

- [x] 稀疏 PAK（上一主仓 `a32decc9`）。实测 EVENTCG2 和 OTHCGB 的索引含前置空条目，已保留 ID 和名称对应关系并拒绝访问空槽。原创夹具验证前后空槽、非空条目与非法半空记录。macOS 音视频 13/13、无音视频 ASan/UBSan 10/10 通过。

- [x] 序章遮罩和头像（上一主仓 `cc4018f5`）。模式 16 的全屏过渡图和模式 9 的窗口头像按层处理。macOS 音视频 13/13、无音视频 ASan/UBSan 10/10，宿主与扩展构建成功。默认入口选首项，8878 tick、181 条消息，在偏移 30132 的 CUSTOMMOVE 停止。头像裁剪位置待原作比对。

- [x] 首次选择后继续跟踪（上一主仓 `2ab0d595`）。`luca-trace ROOT '' --continue 0` 选择首项。参考 LucaKit 的 40 帧全景震动近似实现 QUAKE，波形与参数映射未对照。验证复位后像素一致。音视频 13/13、无音视频 ASan/UBSan 10/10、宿主及扩展构建通过。RB 由 19 条消息推进至 31 条，在 6956 的 IMAGELOAD 模式 16 停止。

- [x] 默认入口首个选择点（上一主仓 `96577cc3`）。macOS arm64，Godot 4.7.2 headless，真实 RB 隔离资源，SDL dummy，中文，游戏库路由无脚本覆盖。标题开始后播放 17 张开场图，推进 14 条消息。四个选项分别到达 3280、3482、3688、4012，每次回滚及销毁重建后 F9 恢复的画面哈希均为 1356495068。修正 VARSTR 直接赋值的三个零结尾 UTF-16 字段。v2 存档保留图层插值进度并兼容 v1，历史记录改在宿主更新结束后捕获。音视频 Release 13/13，无音视频 ASan/UBSan 10/10。Mayohiga 只处理参数 0 的开场，资源映射根据实库推断，每张暂定 4 秒，尚未对照原作时间和音效。

- [x] RB 标题页（上一主仓 `01957233`）。使用安装包内的背景、标志和版权图，原生绘制开始、快速读档和章节选择。Native Host 在第 1 tick 读回 1920×1080，独立实库测试验证菜单、上下翻页、章节启动和临时目录中的快速读档。开始后在默认脚本偏移 788 报告 Mayohiga(0)。标题按钮命中测试和原有 12 个音视频测试均通过。

- [x] P3 图层混合（上一主仓 `ba218438`）。BMODE 0/1/2、混合模式存档回读、无参数 VOICE 按等待语音结束处理（推断，待对照）。macOS 音视频 Release 12/12、无音视频 ASan/UBSan 9/9，宿主及扩展构建通过。RB 显式进入 7 月 25 日序章，从偏移 0 开始，865 tick、14 条非空消息后到达首个四选项。尚未从默认入口通过 Mayohiga。

- [x] P2 五款游戏配置识别与差异处理（上一主仓 `c05ffb83`）。读取包内任务表，处理 LOOPERS 的指令偏移、全局字符串表、JUMPPOINT、LOG_BEGIN。macOS Release 音视频 12/12、无音视频 ASan/UBSan 9/9，宿主及扩展链接成功。实库默认入口均未通过，RB 788 TASK 16 Mayohiga，AIR 1376 opcode 137，Kanon 32 opcode 130，Harmonia 186 opcode 135，LOOPERS 56 TASK 2 Light_disp。偏移为字节数。

- [x] P4 MVT（上一主仓 `0d1c814a`）：基于 PAK 条目的有界 AVIO 读取，按 PTS 推进、循环和图层释放，支持下方与右侧透明平面。macOS 音视频 Release CTest 12/12、独立无音视频 ASan/UBSan 9/9，宿主和扩展链接成功。RB 701、708 均在 10 tick 内更新 5 次，透明度范围分别为 0–161、144–255。透明度暂取转换后遮罩红通道，未对照全部特效和性能。

- [x] P4 WebM 子项（上一主仓 `2594649d`）。独立 FFmpeg VP9/Vorbis、SDL3、MOVIE 等待、暂停、结束与跳过。macOS Release CTest 12/12，含原创合成短片，Native Host 合成回归、仅 Luca 扩展链接成功。RB 实库片头单独解码 120 tick，1920×1080 共 60 帧、192896 个采样。未验证完整影片同步或默认流程内播放。下一步处理包内 MVT。

- [x] P3 文本（上一主仓 `09d34b0a`）：`luca.language` 支持 ja/en/zh，中文使用 FONTZC 图集，分离姓名、处理变量及换行、保留注音基文。RB 指定序章三种语言各执行三条 MESSAGE，帧序号均为 62/80/82，音频 CTest 10/10、无音频 ASan/UBSan 9/9。未实现注音小字、颜色及字号控制。

- [x] P5 历史回滚（上一主仓 `feb5d408`）：保留至多 128 条、8 MiB 的会话快照，Page Up 回到上个停点。macOS 音频 Release 10/10、无音频 ASan/UBSan 9/9，宿主与扩展链接通过。指定 RB 章节回滚到选项后像素一致，改选另一条分支并回退到首条消息成功。未做历史列表 UI。

- [x] P5 存档落盘（上一主仓 `0968e1aa`）。可写目录内按脚本包标识隔离 0–99 槽，临时文件写入后替换，F5/F9 使用槽 0。macOS Native Host 合成用例关闭后重建并恢复选择。RB 指定章节实库使用临时存档目录，恢复后选择画面逐字节一致。音频 CTest 10/10、无音频 ASan/UBSan 9/9，扩展链接成功。未验证移动端文件系统。

- [x] P5 内存快照（上一主仓 `d37d0fee`）。对话和选项处支持版本化 C ABI 存读档；恢复校验脚本、指令位置、调用栈和数据完整性，动画按目标位置恢复。音频 CTest 10/10、无音频 ASan/UBSan 9/9，宿主和扩展链接通过。指定 RB 章节销毁实例后重建，读档选择画面逐字节一致，分支落在 506/924。尚未验证宿主落盘。

- [x] P1b 游戏库章节路由（上一主仓 `c932dcb1`）。Luca 详情页新增六语启动脚本设置；原样传递包内名称，留空走默认入口。Godot 启动测试通过；C++ 检测和启动选择 15 例 841 断言通过。隔离实库 Godot `resolve_game_launch` 使用 library 请求重放两条分支并重开，哈希符合预期。未人工点击完整 GUI。

- [x] 真实章节分支（上一主仓 `d7f42fcc`）：RB 指定脚本从入口执行，两次推进后到达偏移 320 的选择。`luca-trace` 分别选择 0/1 后到达 506/924 的 MESSAGE。macOS Godot 4.7.2 headless、SDL dummy 下 `tests/branches.gd` 键盘选择 0、指针选择 1、重建后再次选择 0，三个前置帧哈希一致，分支后结果不同且首条可重现。音频 CTest 9/9。macOS 存在 Godot 和静态 SDL3 的 Rumble 类重复警告。默认游戏入口及完整 GUI 仍未验证通过。

- [x] P3 动画（上一主仓 `d957eec5`）：MOVE、FADE、SCALE、EVSCROLL 基本参数，分离待提交场景与显示图层，等待对话时继续转场。音频 Release CTest 9/9，无音频 ASan/UBSan 8/8；宿主序章三幅帧序号更新为 62/80/82，扩展链接通过。CUSTOMMOVE 仍不支持。

- [x] 无界面 `luca-trace ROOT [SCRIPT]`（上一主仓 `46389931`）。遇到选择、正常结束、预算上限、错误时停止。音频 CTest 9/9。RB 默认入口 121 tick 停于 788 TASK 16。指定序章自动推进 4 条消息后在偏移 586 遇到 opcode 92，未完成该章。

- [x] P4 音频子项（上一主仓 `53a3e6f8`）：Vorbis 解码和 SDL3 流式提交，MESSAGE 语音、BGM、SE、循环、停止、淡出及暂停恢复。macOS vcpkg 音频构建 9/9，独立无音频 8/8，宿主与扩展链接成功。SDL dummy 下 RB 语音、音乐、音效共排入 39552 个采样，指定序章三帧回归一致。未做听感、实机音频、视频、音画同步或移动音频构建验证。

当前 RB 默认入口已通过首次四选项及回滚读档。下一步沿序章检查后续指令、演出准确性和性能，补齐其他游戏专用指令及实机验证。

- [x] P6 核心交叉编译（上一主仓 `8c149573`）。macOS arm64 Release 与 Debug ASan/UBSan 各 8/8，含 C17 ABI。Android NDK 28.2 API 26 arm64 和 iOS 15 arm64 核心静态库编译通过。Zig 0.14.1 Clang 交叉编译 Linux/Windows x86-64，系统 ranlib 不识别目标，改用 llvm-ar 重新归档并成功链接会话测试 ELF 和 PE32+。后四个平台未本地运行，未交叉验证完整宿主。已配置私有库 CI 矩阵。

勾选表示通过对应验收。未勾选的功能以日志明确列出的子项为限。每批先核实私有提交，再更新 gitlink。主仓提交号在下一批补记。

- 2026-12-12 P0a 从 `432ac63bb7` 创建 `feat/luca-runtime`，GitHub 返回 PRIVATE 和空库。本地发现五个游戏目录。尚无代码、合成测试、平台构建或实机验证。下一步建立核心与宿主契约。
- 私有根提交 `ecc6981`，已核实远端 main 和默认分支。子模块规范见 `packages/AetherLuca/AGENTS.md`。
- PAK 读取器私有提交 `ad9d459`。
- P0b 私有提交 `c5d9814`，宿主适配使用 `AetherLucaRegisterRuntime()`。
- 数值 VM 私有提交 `4cf5f6a`。
- CZ 解码私有提交 `ae2784f`。独立上游 LucaKit Release 测试 9/9。Swift 仅用于开发对照。
- 字符串与跨脚本 VM 私有提交 `a7fa038`。
- 图片缓存与覆盖私有提交 `bdf5ca6`。
- 图层渲染私有提交 `232fc8d`。
- 对话与选项私有提交 `3d08cdb`。
- 画布与序章验证私有提交 `c184e80`。
- 日志回归测试私有提交 `f3ce6e6`。
- C ABI 与五平台核心 CI 私有提交 `29f3ef9`。
- Vorbis 与 SDL3 音频私有提交 `6712faa`。
- 章节连续执行工具私有提交 `5ab0c7e`。
- 图层动画私有提交 `48b3cf3`。
- 真实分支重放私有提交 `3b9f0dd`。
- 游戏库路由重放私有提交 `76794af`。
- 内存快照私有提交 `b725e30`。
- 存档槽私有提交 `505c4b4`。
- 历史回滚私有提交 `021d0db`。
- 三语文本与消息标记私有提交 `503dd17`。宿主按 Aether 界面语言选择，中文与日文以外使用英文。Godot 启动路由和原生宿主回归通过。
- WebM 播放私有提交 `3ba74e6`。
- MVT 图层私有提交 `6200c7e`。
- 游戏配置私有提交 `5bfacc2`。Harmonia Native Host 在 tick 301 返回 1280×720 帧描述，尚未确认该帧有可见内容。
- 序章图层混合私有提交 `41526f3`。
- 标题页与章节菜单私有提交 `7363628`。
- 默认开场、VARSTR 和动态选择点恢复私有提交 `b4064bf`。
- 震屏和连续选择跟踪私有提交 `a64b067`。
- 窗口头像与遮罩私有提交 `97f4c2a`。
- 稀疏 PAK 私有提交 `3fbf71b`。
- [ ] [私有库 Actions 48935693584](https://github.com/AetherKiri/AetherLuca/actions/runs/48935693584) 五个任务均因账户付款或消费限额问题未启动，实际运行步骤为零。需管理员检查 Billing & plans 后重跑，不能计作平台实测。
- [x] Godot 4.7.2 headless 加载本批 macOS GDExtension，隔离工程中 AetherRuntimePlayer 对 RB 探测 980，指定序章同步打开，两次回车和暂停恢复，读回 1920×1080 帧序号 62/65/68，三个哈希不同，日志写入 writable/aether-luca.log。未跑完整图形界面。
- [x] 宿主日志隔离（上一主仓 `4e9f8f46`）。同步与异步启动 Luca 时仅使用宿主指定的可写目录，改为追加独立日志。macOS Native Host 合成回归通过，包括已有游戏目录日志保留检查；Godot 扩展重链接成功。
- [x] P3 实库指定章节验证（上一主仓 `7bee6fbd`）：按脚本声明设置画布，SETCGFLAG 记录在会话内。macOS Native Host 隔离根通过 startup_script 从某一序章首指令执行；两次回车，暂停恢复，读回三幅不同的 1920×1080 RGBA（序号 62、65、68）。独立核心同序号分别停在三条不同的 MESSAGE。合成 CTest 7/7，宿主合成回归和扩展链接通过。非默认入口；未确认额外图层参数及转场样式，语音未播放。默认入口仍受 TASK 16 阻塞。
- [x] P2/P3 合成验收（上一主仓 `a5829abe`）：MESSAGE、带条件的 SELECT、保留原始选项序号、GOTHIC1 图集和简单换行。macOS arm64 Release CTest 7/7。Native Host 用原创 PAK 及字体完成首帧、暂停恢复、键盘推进、键盘/指针选择、两条分支像素验证及重建会话。扩展链接通过。RB 真实字体绘制测试产生非零像素，尚未验证原作排版或真实对话。下一步查证 TASK 16、窗口和 CG 标记行为，再继续真实启动。未测其他平台。
- [x] P3 图层子项（上一主仓 `0a358145`）：按类别和索引排序、居中放置、裁剪、透明混合、批量移除、逐帧交叉淡化及点击结束。Release CTest 6/6、宿主合成帧、扩展链接通过。画布尺寸暂取首图，真实游戏尚受 TASK 16 阻塞。下一步补齐对话、选项和字体。
- [x] P1a 图片读取（上一主仓 `d44378a7`）：`patch/files` 单文件优先、拒绝路径穿越，按会话维护 32 MiB 解码图 LRU，超限单图绕过缓存，活动帧另计。加入 BS 和 F_BS 表情合成规则，真实表情待对照。Release CTest 5/5，宿主合成帧和扩展构建通过。非图像补丁未接入。`_task` 一基编号 16 指向 Mayohiga，语义尚未确认。
- [x] P2 子项：上一主仓 `d3ebd742`。VARSTR 直接赋值和按脚本的 `_varstr` 引用、UTF-16 代理对、JUMP/FARCALL/FARRETURN。CTest 4/4 和宿主合成帧通过。RB 隔离启动已执行 120 个 tick，第 121 个停在偏移 788 的 TASK 16，无真实帧。字符串模式语义基于样本推断，未完成全脚本对照。等待期间查询帧会报 invalid state。下一步确认 TASK 16 的语义及处理首帧前的宿主状态。
- [x] P1c 图片子项（上一主仓 `89ddce56`）：CZ0–4、两种 LZW、调色板、行差分及带裁剪的透明叠加。Release CTest 4/4，宿主合成帧和扩展构建通过。RB 六个包的首项分别解码，与固定版 LucaKit 比较尺寸及整帧 RGBA FNV-1a，6/6 一致（含字体图集）。未验证全部图片、自动表情匹配和字形排版。
- [x] P2 数值表达式、赋值、算术、位运算、条件跳转、GOTO 与脚本内子程序。上一主仓 `e332dda0`。Release CTest 3/3，含深度、溢出和非法目标。宿主合成帧通过，扩展重链接成功（原宿主 Apple UI 对象部署版本 27.3/27.2 警告）。隔离实测 RB 从偏移 24 前进到 586，停于 VARSTR。下一步验证字符串语义、跨脚本调用与资源解码。
- P0b 前一主仓 `42128706`。macOS arm64 Ninja + vcpkg 清单配置 `-DAETHERKIRI_RUNTIMES_DEFAULT=OFF -DAETHERKIRI_ENABLE_LUCA=ON -DBUILD_NATIVE_HOST=ON -DBUILD_TESTING=OFF -DENABLE_TESTS=OFF -DBUILD_TOOLS=OFF`，仅 LUCA，Native Host 及 Godot 扩展链接成功。独立 CTest 2/2，`luca-host-test` 注册、探测、打开、暂停恢复、点击、读回合成 CZ0 像素成功。Godot 4.7.2 headless 启动路径、输入、触摸（164 项）通过。Python runtime selection 7/7、私有模块初始化模拟 2/2。CI 密钥及移动设备未验证。
- 五款实库探测均为 980。首个逻辑帧均因未支持指令停止。RB 经 Native Host 在偏移 24 遇到 IFN。首次宿主运行覆盖了 RB 根目录已有的 Aether 日志，未备份。已修正测试并复验日志写入临时目录。未验证真实画面或可玩性。当前仅单层 CZ0、简单等待和立即数赋值。下一步补齐表达式和条件跳转。
- [x] P0a 主仓 `c058b991` 已推送。P0b 探测依赖的 P1a 读取器已支持按名和 ID 限量读取。macOS arm64 AppleClang 21 Release CTest 1/1，通过截断、越界及稀疏文件 4 GiB 测试。只读检查 AIR、Harmonia、Kanon、LOOPERS、RB 的脚本包索引及首条读取，分别为 35、18、42、29、427 项。尚未验证执行。非清单模式缺 Catch2 和 spdlog，改用新 vcpkg 清单目录后全关闭的宿主和扩展构建成功。下一步接入 Provider。

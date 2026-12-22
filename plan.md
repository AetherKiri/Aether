# AetherLuca 原生运行时

## 当前迭代

- `23643de` 接入赛事片尾的本地排版读取、滚动、音乐、战绩与淡出。隔离实库三种语言设置均自然播完，另以定点解锁的搭档连胜五场后进入片尾并跳过，确认回到脚本。已测排版边界与战绩隔离，尚未核对原版动态转场、全部收尾技能字幕及剧情解锁全程。
- `59b0675` 接入两种独立于比赛的剧情演出、分帧图片序列、音效与窗口显示进度。隔离实库六处脚本入口逐项存读档，继续相同帧数后六组完整画面字节一致，已核对旧版续行存档和失效记录拒绝。当前验证覆盖重放一致性，震动、淡出时序和原版逐帧差异待核对。
- `df023d3` 统一按扩展头读取不同压缩方式的画布、裁剪原点和锚点。两种压缩的合成夹具和窗口相关回归通过，五个隔离实库均从标题到达前三条消息。低分辨率窗口的等待图从整张四帧条恢复到单帧，仍需核对交互区和更多动态演出。
- `b2c97ff` 补全多分辨率动画的独立读取边界和灰度透明度图解码。三款实库中的 104 个动画均可读取首帧，原先中断的资源已测 720 个逻辑帧循环。未逐帧验证全部素材，仍需继续跑实际剧情。
- `58521a0` 调整四款游戏的启动图顺序和三款标题菜单位置，修复新游戏入口与强制等待。三款实库新档分别推进超过 1200 次对白确认，另一款在动态资源播放时遇到双流边界问题，正在排查。
- `695746a` 补齐购物选择，处理金额上限、退回提示、重置和确认。实库定点操作在三种语言下都可按输入完成并返回剧情，普通脚本的等待和错误处理仍独立。后续核对标题、手册和输入。
- `0ef411a` 补全动态和静态图层的乘法混合，测试覆盖透明度与存档恢复。实库样本已从段首连续走过此前六处执行中断并正常返回。原生宿主整套检查中另有一项检测测试未通过，待确认构建和测试版本。
- `3d481a6` 补全指定图层的色调请求，恢复动画轨迹和未消费的载图设置。实库已越过色调指令，读档前后 1920×1080 画面逐字节一致。后续动态素材仍需处理另一种混合方式。
- `7bcf14c` 接通技能注册与触发、命中修正、装备损耗及独立对战记录。中文新档通过剧情单打，定点验证连续打完三轮晋级和两场追加赛，另测自由赛失利及赛前转场。29 项常规测试通过，两项需配对实库证据。部分技能特效、状态和隐藏事件仍待核对。
- `5d83bf9` 遮罩转场支持三种混合曲线及相反方向。六种模式均验证灰阶、转场中读档和结束帧，三款实库经过对应转场。其中一种模式在原始追加赛入口还依赖技能初始化，下一步继续核对。
- `5911eaa` 补全缩放中心与从零尺寸放大的演出，修正超界裁剪、负片、去色和存档恢复。两款实库已定点复核气泡与背景位移，六项合成测试在 ASan 和 UBSan 下通过。另一款实库继续推进时遇到尚未支持的遮罩转场。
- `491ecfa` 支持独立移动轨道、待绑定图层的透明度请求及其存档。9 项聚焦回归通过，实库已越过两处中断，连续 7 个对白点读档文本和画面一致。新发现从零开始的缩放动画和缩放中心仍待实现。
- `ad12d74` 校验器按资源类型读取静态图和动画首帧。五款实库合计 1898 条具名请求完成解码，覆盖 1128 个不同资源，包含 2 个动画。另有 26 条未获确认的短名或数据请求和 1 个未匹配的字体文件名，完整实库检查仍记为未验证。
- `7ad8cfd` 加入选人、自由赛、组队和淘汰赛，回退保留地图状态。中文版实库新档正常进入对手选择并打完单打，定点验证覆盖双打三轮晋级、追加赛重试和自由赛失利，352 组抽签断言通过。特殊技能和后期剧情仍需对照，另有一款游戏的实库资源校验遇到格式不匹配。
- `58a34a9` 修复恢复会话时丢失游戏目录和存档目录的问题。合成宿主测试覆盖读档后用菜单另存、读回新槽与返回标题，实际平台的跨进程恢复仍需验证。
- `148a018` 依据原版交互把预选、设置和取消分开，校准地点、剩余次数与选择界面。相同实库输入在校准前后抽取结果一致，六张本地对照图仍有缩放和高亮时序差异。原版在第二次放置前退出，未完成原版对战逐帧对照。
- `9fe9fd0` 给本机调试工具增加单次请求超时和子进程内存采样，只终止当前工具持有的播放器。超时、超额和重新打开测试通过，原生实库收集与对战验证采样峰值约 232 MiB。采样不保证捕获瞬时峰值，后续使用已采集的原版对照材料和受限的本机运行验证。
- `52d97c3` 根据原版键盘操作校正地图初始焦点，优先使用仍可见的上次选择，未记录或失效时选择第一个有效地点。实库上午和下午地图已逐项核对，按方向键、确认和读档后的位置正确，尚未逐日对照后期分支。
- `b6d2900` 接入收集、组牌与对战的脚本交互。合成测试覆盖强弱两组胜负、取消和设置错误，实库新档经过两次地图选择、投放与次日收集、组牌、对战再回到次日下午地图。已对照原版首张地图，仍需核对各场景的布局、特殊技能和后期排行，活动进行中的存档暂不支持。
- `38705da` 单打支持教学、计时回球、计分及脚本回调。实库从比赛任务完成教学和十球模式，另从空入口到达邀请。原版对照到发球和失误反馈。校正消息窗光标、选项图集与立绘锚点。技能、完整双打和原版计时仍待验证。
- `85cf596` 原生查询通过脚本变量读取球员、胜场、持有、卡组与排名。实库独立入口验证成功写入带下标的两组解锁标记和队员编号，合成检查覆盖越界、表达式短路与重复加卡。比赛和抽取的完整路径单独验收。
- `58cb45e` 地图按任务注册的条件筛选可见目标，使用本地化图集和位置命中，确认后由实际脚本分派。两版资源各核对 27 个时段及 206 条静态分支。指定任务入口复测全部 27 处的打开、等待和读档，首期点击后实测进入目标场景。地图首入特效、完整流程和逐帧原版对齐仍待核实。
- `403f3ee` 原生地图与对话任务会停在输入点，确认后写回所选返回号。合成回归覆盖等待多个 tick、两条分支、键盘确认和读档重入。各时段的实际按钮及小游戏流程另行验证。
- `034eb9b` 语音音量按资源表的行数和掩码宽度读取。LOOPERS 脚本 15 的第 8 号预设和首个等待已通过实库复测，后续停在偏移 23824 的 MOVE 控制位。增益与原版设备输出尚未配对。
- `9333fd7` 连续消息、注音组和相机震动支持跨等待与私有存档还原。五款脚本的三语消息语法扫描已通过，变量值用占位符。LOOPERS 实库在五处对话和等待点重载后文本与整帧一致。媒体构建通过 25 项，原版差分及完整资源核验仍缺独立证据。
- `3b59cc2` 当前场景保留有上限的可见图层缓存。Reflection Blue 同一开场在首条消息停留 120 步，macOS arm64 Release 固定时钟两次取样分别耗时 11.67 秒和 0.68 秒。九个有效画面的脚本位置、序号和 RGBA 摘要一致。该对照不包含宿主显示和原版时序。
- `4bd7e8f` 新增本地交互式调试宿主和按需取帧的 stdio MCP。通过隔离档运行五款游戏，复测从标题进入剧情、读帧和输入，另用合成夹具检查暂停、分支选择与档案隔离。固定时钟结果不代表设备播放延迟。
- `9a2a91d` 五款安装均从空入口进入标题，再经确认键进入首条对话。媒体构建通过 24 项合成检查，缺少完整原版证据的两项跳过。标题动效及通关后的菜单仍待对照。

## 当前兼容性验收标准

以同版本原版 LucaSystem 的独立观测为基准。见 [架构审计](packages/AetherLuca/plans/001-lucasystem-audit.md) 和 [差分录制约定](packages/AetherLuca/README.md#original-recordings)。以下既有记录中的自制菜单、按章节进入、模拟地图和奖励、估计动画、到达分支以及合成测试均不能证明兼容性。当前提供程序会在多入口无法判定、缺少原生窗口或任务语义时明确停止。没有原版观测的场景保持未验证。

- [x] 已核对五款 Windows 实库的版本、脚本表和任务调用点。AIR、LOOPERS、RB 的原版启动日志与本地 EXE 版本及脚本包、参数包的名称和条目数相符。Kanon 和 Harmonia 缺原版日志。五款发行版在独立的 CrossOver 26.3.0 Windows 10 x64 容器中均因 `SteamAPI_Init` 找不到运行中的 Steam 客户端而退出，返回 53。未取得新的启动日志或可配对帧。当前宿主在显式 RB 流程入口的偏移 788 报告 `Mayohiga` 未支持。
- [ ] 在能正常启动发行版的已授权环境中，以空白系统档采集实际加载的脚本包、版本、资源摘要、首指令、首帧、任务及输入响应，复测有存档启动。
- [ ] 配对验证读写档、设置、鉴赏、路线条件、小游戏和逐帧动画，包括中断及重启。

## 当前修复范围

目标是实现通用 LucaSystem 兼容运行时。五款安装用于交叉验证不同版本的资源和指令约定。Aether 通过 Provider v1 C ABI 负责探测、输入和帧呈现。核心负责按实例隔离的资源、脚本、任务和播放状态。公开构建缺少可选包时关闭 Luca。

- [x] 保留有界 PAK、CZ、表达式、舞台和媒体基础设施。移除自制标题、菜单、地图推断、剧情捷径、物品奖励和估时卡片。宿主仅提交运行时产生的帧。显式脚本及私有 `.als` 限于诊断。
- [x] 将合成夹具、原版资源日志和完整原版录制分开验收。差分比较器检查脚本位置、原始指令、任务、输入结果、变量、档案标志、像素和等待时间。缺少录制时标为未验证。
- [x] 核对五版静态分派中的窗口关闭、音频等待及选择器。三份日志有 73 组不同包头观测，1129 次具名图片请求。AIR 有 1 个未调用的脚本任务槽在日志中缺名。LOOPERS 缺独立 `FONT16.PAK`。整批资源证据不完整。
- [x] 对照五版消息记录和 `_arflag` 的逐场景索引。诊断 VM 分离普通消息、续写和 `LOG_BEGIN`。读档重入保留原指令和原语音字段，实际音轨及首次变为已读的事件单列。
- [x] 按五版分派区分普通停止、独立释放、音乐交接及等待重入。单列延迟请求和生效事件。同通道的播放对象按起播顺序比较。私有诊断档 v16 保留待播步数和单次音乐完成状态，遇到无法恢复的淡出、音乐对象淡入或待执行音效释放时拒绝存档。
- [x] 将两版扩展音效的延迟起播、时限、通道音量、包内增益及 `_se_adjust` 分开处理。私有诊断档拒绝丢失待播或限时对象。其他版本的未知长负载保留停止诊断。
- [x] 统一隔离宿主与清单的安装树选择。差分协议 `luca-observations-7` 记录原版实选脚本包及摘要和原始 32–35、61、62、111、113、122、124、134、135 的负载字节。预检独立核对脚本 ID、指令边界、原始编号、消息字段和负载，打开及重启时另行比较候选选包。分开报告未配对证据、候选启动失败、执行中止和停止前的首个可比差异。
- [x] [候选入口诊断](packages/AetherLuca/README.md#candidate-entry-diagnostics)独立核对各次分派及等待重入，默认停在消息，始终停在选择。五款显式入口到首次错误共 980 次候选分派，含 570 条初始化表指令、216 次等待重入和 16 次诊断消息确认。368 次带画面的成功采样包括重复画面，失败步单列。以上不计入原版差分验收。
- [x] 对照五版[图像索引与色面](packages/AetherLuca/plans/001-lucasystem-audit.md#图像索引与色面)，统一图像加载与绘制的色面判断。按后加载的非空行覆盖同 ID，保留空槽原归属。启动核对独立按日志顺序计算 ID 归属，分开比较包内名称和内置色值。
- [x] 按五版[初始化函数](packages/AetherLuca/plans/001-lucasystem-audit.md#初始化表分派)的顺序分派字符串、样条、震动、色面和裁剪表。打开和重启分开核对 512 条字符串与 58 条视觉指令。私有读档和回滚重建表后恢复画面，合成用例核对首错、像素与后续裁剪。原版存档重建时序未验证。
- [x] 候选诊断独立核对初始化表的完整分派序列，区分成功打开、失败前缀和后续运行中止。原版差分保留录制顺序，缺失和乱序事件按首差报告。
- [x] 按[两版静态分派](packages/AetherLuca/plans/001-lucasystem-audit.md#相对计时成对装图与透明度)分离 LOOPERS 的相对时钟与 Harmonia 的成对图像请求。记录等待重入、图层、鉴赏与计时器写入。Harmonia、LOOPERS 与 Reflection Blue（`232050`/`2854F0`/`19E1E0`/`1D52D0`/`1ACE40`）现均按分阶段透明度处理，支持 6/9/10 字节扩展 `noSkip`（`a6`）和 `autoRemove`（`a9`），RB 另支持 `kind=255` 分组 `4..7` 透明度（按 `1D3F09` 整数截断乘算且不含 `autoRemove`）。私有检查点升级为 v19 保存层与分组透明度及标志并拒绝旧 v18/v17 检查点。五款实库共 20142 条 `FADE` 指令均为 `undecoded_fades=0`（Harmonia 207/57：`noSkip=13`、`autoRemove=16`；LOOPERS 1394/38：`noSkip=5`、`autoRemove=2`；RB 6572/35：`noSkip=6`、`autoRemove=29`；AIR 11966/0；Kanon 3/0）。AIR `199B80`/`1F67D0` 与 Kanon `195DF0`/`1EF2E0` 亦见分阶段写入结构，因无扩展或分组请求，暂未切换，待完整核对提交与推进函数。
- [x] 静态核查并接入 AIR 原始 `137`（`HAIKEI_SET`，`0x2F7520`，11966 处均为空负载且紧跟 `FADE`）的无切换分支与 RB 4 字节 `DRAW_WAIT`（`0x2286D9`，脚本 7 共 13 处 `(10, 8)`，`flags & 8` 仅在自动播放标志 `0x89942C` 置位时等待）。AIR 显式入口 `seen163` 越过偏移 1376 后推进 64 步、确认 3 条消息（67 次带画面采样、60 次绘制等待、1 次音频等待），诚实停在脚本 1 偏移 1550 的 `CLOSE_WINDOW`（41）。同步静态定位 Harmonia `LOG_BEGIN`/`LOG_END`（`0x190E2C`/`0x1B7780`）、Kanon `CLOSE_WINDOW`（`0x1934F0`，20 帧动画）、LOOPERS `cLight_Disp`（`0x307CD0`）、RB `cMayohiga`（`0x456360`）；上述原生窗口与任务保持诚实失败封闭。
- [x] 在 `luca-inventory` 补齐 `MESSAGE_WAIT`（38，45 处）、`STOP`（54，112 处）、`SHAKELIST`（65，1061 处）、`CUSTOMMOVE`（92，2515 处）、`QUAKE`（106，1026 处）与 AIR `HAIKEI_SET`（137，11966 处）的静态负载长度校验及计数，五款实库合计 16725 处均达到 `undecoded_motion=0`（加上 `undecoded_sound=0` 与 `undecoded_fades=0`）。对应动画/停止行为因缺原版运行录制仍保留诚实停止。
- [x] Batch 5（双层验收第一层：基于五版静态反编译实现，原版 Steam 实时录制仍独立跟踪为第二层待验收项）：扩展 `src/text/markup.h` 完整解析五库全部 10 类 `$` 文本控制码（`$S###`/`$S`、`$C[rrggbb]`/`$C[]`、`$A#`/`$A`、`$[base$/ruby$]`、`$[group$]`、`$d`、`$w`、`$b`、`$I<n>{<m>}`）；按五版静态分派实现 `CLOSE_WINDOW`（41，`frames=-1/-2/N` 与 `keepFlag`、清头像槽 `RB 7 / AIR 9 / 其余 8`）、`MESSAGE_CLEAR`（37）、`MESSAGE_WAIT`（38）、`LOG_BEGIN`/`LOG_END`（43/45）及 `MESSAGE`（36）的 `Undo|Wait|Continue|Finish` 与空 flush 语义（全库 689/689 处空 `op36` 经核实均紧跟 `Continue` 前驱）；保留 `nativeWindows` 原生窗口硬拒绝及未知标志/非法参数失败封闭。实库诊断复测：`AIR seen163` 推进至 `step 240, offset 9072 (op 40 SELECT)`（83 条消息、323 帧采样）；`Kanon seen050` 推进至 `step 420, offset 10368 (op 119 MOVIE)`（73 条消息、493 帧采样）；`Harmonia 届けたいメロディー_00章` 跨章推进至 `step 4791, script 2 offset 236 (op 124 task 2)`（58 条消息、4547 帧采样、15 次成对装图等待）。
- [x] Batch 6（双层验收第一层：原版 Steam 实时差分录制仍独立跟踪为第二层待验收项）：新增 `src/render/window.{h,cpp}` 实现 `WindowRenderer`，按需加载各库 `PARTS.PAK`（`MWIN0`/`MWIN1`、`SELWIN`、`CURSOR`/`cursor`）与游戏位图字体（无包夹具回退半透明框与占位字形），支持富文本着色与对齐、逐字推进与等待光标、关闭淡出、选择框命中/悬停/键盘上下键焦点（Win32/Android/Godot 键码）及居中日志叠加；在 `src/text/font.{h,cpp}` 增补 `measure()`、`drawTinted()`、`loadGameFont()`；在 `src/provider/provider.cpp` 接入 `ENGINE_INPUT_EVENT_POINTER_MOVE`；在 `src/session.cpp` 启用 `nativeWindows`（`op 36/40/43`），`luca_choose`/`luca_advance` 仅在启用 `window` 时推进 `serial` 以保持无窗口基准回归稳定。实库隔离 `runtime` vs `vm` 对比：`AIR seen163`（step 61, 1280×720）`top_diff=0, bot_diff=222696`，`Kanon seen050`（step 155, 1280×720）`top_diff=0, bot_diff=484341`，两者均完成“首击显全行、次击推进”；Harmonia `runtime` 整段 2500 步内因开场无 `op 36` 未触发普通对话框比对。
- [x] Batch 7（双层验收第一层：原版 Steam 实时差分录制仍独立跟踪为第二层待验收项）：新增 `src/vm/boot.{h,cpp}` 实现原生 `BootFlow`，并在 `Profile::defaultEntry()` 绑定五款已识别发行版的规范入口（AIR `seen163`、Harmonia `届けたいメロディー_00章`、Kanon `seen050`、LOOPERS `シナリオフロー`、RB `00_シナリオフロー`）。`openRuntime` 无显式脚本时惰性解码 `SYSCG.PAK` 启动徽标与警告页（20 帧淡入/90 帧停留/20 帧淡出，支持按键/点击跳过），进入真实背景/Logo/版权图/箭头组成的标题界面（`NEW GAME` / 有存档时启用 `CONTINUE`），确认后无缝切换至规范入口脚本或载入存档；诊断 `luca_open` 与未知 `Profile::Common` 多入口仍保留 `-3` 启动歧义硬拒绝。五款实库隔离空入口冒烟均通过并进入各自唯一哈希标题画面与入口脚本。
- [x] Batch 8（双层验收第一层：原版 Steam 实时差分录制仍独立跟踪为第二层待验收项）：从实库 CZ4 头部字节 `28..31` 解析 `anchorX`/`anchorY`（AIR `1016×720` 为 `(508,720)`，Kanon `960×720` 为 `(480,720)`，RB/LOOPERS 亦有对应头部锚点），放行并像素级定位 `AIR kind=2`（9021 处）与 `Kanon kind=1`（7547 处）立绘锚点；基于 `AIR 0x199B80`/`0x1F67D0` 启用 AIR `stagedFades()`（v19 检查点）；按 `AIR 0x2F7520`/`0x1F5ED0` 实现 `HAIKEI_SET`（137）完整守卫与切换分支（修复 `change()` 仅通知 observer 未更新 `vars` 的问题，切换/回退同步写 `vars[30022]=0` 及 `vars[8002]=0`）。
- [x] Batch 9（双层验收第一层：原版 Steam 实时差分录制仍独立跟踪为第二层待验收项）：全库扫描并接入 `SELECT`（40，AIR/Kanon/RB 共 478 处：`flags & 0x4000` 及可选 4 字节 `(skipFlag, count)` 尾部并校验选项数）、`MOVIE`（119，全库 12 处：支持 `0`/`1`/`2`/`4`/`8` 字节尾部并保持未知布局失败封闭）、头像层（`RB kind=7 mode=9` 2201 处与 `LOOPERS kind=8 tag=9` 1031 处，于消息窗左下定位并由 `CLOSE_WINDOW`/`MESSAGE_CLEAR` 清理）、`MOVCG`（`RB kind=3 mode=5` 208 处）与全部剩余 `IMAGELOAD`/`IMAGEUPDATE` 变体；`luca-inventory` 新增 `imageloads`/`imageupdates`/`undecoded_imageload` 审计，五款实库合计 74277 处均达 `undecoded_imageload=0`。实库诊断复测：`AIR seen163` 首次无错抵达 `status="choice"`（`rc=0`, step 241, 324 帧采样）；`Kanon seen050` 无错播放 `Kanon_OP.webm` 至 `step_limit=2000`（2073 帧采样）。
- [x] Batch 10（双层验收第一层：原版 Steam 实时差分录制仍独立跟踪为第二层待验收项）：完成跨配置放行（`SCISSOR` 79 支持 RB/LOOPERS/Harmonia 的 `4B`/`10B` 矩形、`DISP` 87 放行 RB、`PRIORITY` 98 放行 LOOPERS、`CHAR_VOLUME` 130 支持 `0B` 复位与 LOOPERS）及全部低频视觉指令（`SWAP` 93、`NEGA` 102、`SATURATION` 96、`UVWH` 99、`MASK` 88、Harmonia `raw 136` `FULLQUAKE_ZOOM`、`COLORLEVEL` 101、`TONECURVE` 103、`DELAY` 80、`ARC` 57、`ROT` 60 及各版偶发校验指令 `39`/`50`/`67`/`70`/`71`/`82`/`94`/`117`/`125`/`127`/`129`），在 `Stage` 实现 `swap`、`nega`、`saturation` 与 `crop` 像素处理。`luca-inventory` 新增 `visual_ops`/`undecoded_visual`，五款实库 781 处均达 `undecoded_visual=0`（与 `imageload`/`fades`/`motion`/`sound` 全部为 0）。
- [x] Batches 11–13（Phase 3，双层验收第一层：原版 Steam 实时差分录制仍独立跟踪为第二层待验收项）：基于 `RB 234030`/`233F40`/`2374F0`/`3983C0`、`AIR 19C220`/`19C130`、`Harmonia 198470`/`19B870`/`2EEBC0` 与 `LOOPERS 144A30`/`2A8C40` 静态反编译接入 `STOP`（54，112 处）、`SHAKELIST`（65，1061 处）、`QUAKE`（106，1026 处，含 RB `13B/17B` 与 Harmonia/LOOPERS `10B/12B` 正弦衰减震屏及零幅停止）与 `CUSTOMMOVE`（92，2515 处，含按预设脉冲/循环振荡位移与 `0` 停止）。具体自定义运动曲线与临时震动检查点快照仍待 Tier 2 原版录制校准。
- [x] Batches 14–17（Phase 4，双层验收第一层：原版 Steam 实时差分录制仍独立跟踪为第二层待验收项）：新增 `src/vm/task_manager.{h,cpp}`（`TaskManager`）实现确定性帧粒子/噪声/滤镜叠加（`SandStorm`、`CollapseNoise`、`SoftFilter`、`Leaf`、`Snow`、`GlassParticle`、`LightDisp`、`SideChange`、`Dizzy`、`EventScroll`、`Moji`、`EndRoll`），并在 `src/vm/native_task.h` 完整解码 Harmonia（5 任务 65 处）、AIR（6 任务 26 处，含 `Flash` 11 字节 `2B` 尾部）、LOOPERS（6 任务 32 处）与 Kanon（11 任务 521 处）全部 28 项任务，`Strings` 补充有界 `byte()` 读取；`session.cpp` 在 `presentedFrame()` 叠加特效并在首帧绘制前允许暂存 `ScreenFlash`。**四款实库（AIR / Harmonia / Kanon / LOOPERS）现均达到六项静态清单全零（`undecoded_calls=0`、`imageload=0`、`visual=0`、`fades=0`、`motion=0`、`sound=0`）**；仅 RB 保留 1637 处任务调用待 Batch 18–19 处理（含 2 处 5 字节 `AllOut`）。实库媒体诊断复测：`AIR seen163` `rc=0, status="choice"`（step 241）；`Kanon seen050` `rc=2, status="step_limit"`（step 2000）；`Harmonia 届けたいメロディー_00章`（拷贝 `HarmoniaFHD.exe`）`rc=2, status="step_limit"`（step 2000, 1698 帧采样, 1383 分派）；`LOOPERS シナリオフロー` 已越过 `Light_disp`，于 `step 2 offset 96 opcode 62 (SCALE)` 暴露出变长 `SCALE`/`DRAW`/`MOVE` 布局需求（Batch 18 一并补齐）。
- [x] Batch 18（双层验收第一层：原版 Steam 实时差分录制仍独立跟踪为第二层待验收项）：基于 RB `0x2275D0`（`case 0x20/0x25/0x30`）与 `sub_140456360` 静态反编译接入变长 `SCALE`（`op 63`：`2/4/12/14/16/18/21B`）与 `DRAW`（`op 74`：`0/2/4/6/8B`）、`ExprHost` `@builtin` 回调（`@称号を獲得したことがある`、`@set_syougou`、`@rescine_syougou`、`@math.rand`）、`AllOut` 5 字节形式、`Mayohiga`（写 `vars[7119]`）、`DateEyeCatch`/`MK`、`TitleShowAnime`、`FontEffect`/`AOFontEffect`/`AOEndFontEffect`、`EfButterfly*`/`EfLightBall*`/`BGPanLoop*`/`Throb`/`RenderShake`/`EFFNoise`/`EFJimaku`/`StaffRoll*`、`MapSelectRB`（读取 `mapSchedule()` 真实分支并回写选择变量）、`DebugSelect` 与 `GraphicDialog`；`CMakeLists.txt` 将 `src/script/map.cpp` 编入核心库。RB `luca-inventory` 未解码任务调用由 `1637` 骤降至 **`66`（仅剩 17 个小游戏任务 ID）**，其余五项静态计数均为 0。实库媒体诊断复测：**`Reflection Blue 00_シナリオフロー` `rc=0, status="choice"`（step 1102, 995 帧, 602 分派, 13 消息, 243 音频等待）**；**`LOOPERS シナリオフロー` 推进至 `step 1281`（1353 帧, 937 分派, 73 消息），停在 `offset 15826 op 36 unsupported empty message`**（Batch 19 修复并补齐 RB 17 个小游戏任务）。
- [x] Batch 19（双层验收第一层：原版 Steam 实时差分录制仍独立跟踪为第二层待验收项）：在 `src/vm/native_task.h` 与 `src/session.cpp` 完整解码并诚实处理 RB 全部剩余 17 项小游戏任务（`ShimakingSetFeed`/`Capture`/`Select`/`VSScreen`/`Fight`/`SelectDeck`/`Ranking`、`ShimamonCard`、`DagashiSelect`、`ShimaponSelect`、`TableTennis`/`Cutin`/`CutinRB`、`RBTennisPartnerSelect`/`Tournament`/`FreeMatch`、`RB_mng_table_tennis_flow`，共 66 处；不伪造捕获、胜负或扣饵）与剩余 11 项 RB `op 18/19` `@builtin` 查询；修复 `LOOPERS` `MESSAGE_WAIT` 后紧跟的空同步 `op 36`（`flags=11`）。**五款实库（AIR / Harmonia / Kanon / LOOPERS / Reflection Blue）全部 30/30 项 `luca-inventory` 未解码计数首次清零**（503 场景、563353 指令、2881 任务调用全部 `0`）。**五款实库隔离媒体诊断复测全部零错误**：`AIR seen163` `rc=0, choice`（step 241, 324 帧, 83 消息）；`Harmonia` `rc=2, step_limit`（step 2000, 1698 帧）；`Kanon` `rc=2, step_limit`（step 2000, 2073 帧, 73 消息）；`LOOPERS` `rc=2, step_limit`（step 2000, 2124 帧, 125 消息）；`Reflection Blue` `rc=0, choice`（step 1102, 995 帧, 13 消息）。
- [x] Batch 20（双层验收第一层：原版 Steam 实时差分录制仍独立跟踪为第二层待验收项）：新增 `src/render/system_menu.{h,cpp}`（`SystemMenu`）原生系统菜单，通过 `Esc`/`M`/右键打开（`H` 直达回顾，`A`/`S` 切换自动/快进），菜单打开时冻结 VM 推进并支持键盘方向键/Enter/Left/Right 与鼠标悬停/点击：包含 **8 槽存读档**（复用 `luca_save_slot`/`luca_load_slot`）、**历史回顾**（`s->history` 滚动）、**设置**（BGM/语音/音效音量 0–100%、自动速度 250–10000 ms、仅跳过已读，立即持久化至 `save::Player`）、**鉴赏摘要**（CG/记录/音乐/奖杯/已读计数）与**返回标题**（`BootFlow::skipToTitle()`）。新增端到端 `startup.cpp` 系统菜单测试；核心 20/20（18 通过、2 跳过）、媒体 26/26（24 通过、2 跳过）、`out/luca-native` 54/54 全部通过。
- [x] Batch 21（最终端到端验收与收尾；原版 Steam 实时差分录制仍独立保留为第二层待验收项）：扩展 `src/media/movie.cpp` 支持 `VP8`/`VP9` 视频与 `Vorbis`/`Opus` 音频并在拒绝时报告实际编码名；完成 **五款实库端到端 `BootFlow → 标题 → NEW GAME → 剧情推进 → SystemMenu` 冒烟（5/5 全部 `rc=0`）**：`AIR`（1280×720, ticks=55, 抵达首条消息）、`Harmonia`（1920×1080, ticks=120）、`Kanon`（1280×720, ticks=120）、`LOOPERS`（1920×1080, ticks=120）、`Summer Pockets REFLECTION BLUE`（1920×1080, ticks=120）；清理临时目录 `/Volumes/yorkyang2333/luca_i64_tmp`。核心 20/20（18 通过、2 跳过）、媒体 26/26（24 通过、2 跳过）、`out/luca-native` 54/54 全部通过。注：未触碰既有 `M packages/AetherKrkr`；未伪造任何 Steam 差分录制。
- [x] 静态核查 `LOOPERS 24C140`、`RB 332BE0`、`AIR 29BBF0` 短名回退（未命中包内名称表后尝试散装 `.cz` 或图像解码，缺失则清空返回 0；三安装 `image/` 内无散装文件且无 `PARTS/`）与 RB `data/65000`（`34E3E0`/`179A30`/`17A290`/`15EC20`/`15FAC0`/`198670`/`1555A0`：`.thm` 占 `64678..65000`，仅文件存在且非空时覆盖日志表导致打印 `data/65000`，绘制仍先查色面表 `1555A0` 按白色绘制），以及 `COLORBG_SET` 零宽高回退视口（`RB 1554B0`、`LOOPERS 6F330`/`6F940`/`6F990`）。原版运行返回与存档目录状态仍未验证。
- [ ] 采集成对图像的预加载和冷启动时间、原版语言变体及鉴赏写入，逐帧核对延迟归零、打断、暂停和重启读档。对照 Harmonia 的 `LOG_BEGIN` 原生窗口及日志生命周期，不用普通消息替代。
- [ ] 采集原版短名查找的文件回退结果、缩略图槽归属和显示帧，复测不同视口下的色面范围、透明度及转场。
- [ ] 用同版本独立录制核实窗口可见时的回调、已读写入时机、音效就绪和重入时刻、增益曲线及采样循环。保留原始指令、任务与消息字段、状态、输入、逐帧图像、源声道数及音轨游标。缺字段或时钟不配对的记录不参与判定。
- [ ] 从同版本原版配对记录中恢复启动任务、窗口、脚本分派、输入及存档生命周期。确认后再启用相应执行路径。

## 当前验证范围

宿主集成与运行时、资源差分均对应 AetherLuca `fb8275055614992ca8e68c44b52e4f0cef46bc40`（上一批为 `cc11f2c9e44caf778c6ade40d63e7f10216c8371` / `fac4a2312b22d05a4b127a0e7cce0a48a4a30f9c`），仍需同版本原版运行录制。

- macOS arm64 已验证独立宿主静态链接、Godot 扩展动态链接、Luca 注册入口导出和打包清单。Godot 4.7.2 无窗口测试覆盖 Astryx 详情页的 Luca 与 QLIE 启动脚本入口及 QLIE 宿主设置。Android 配置测试 12 项和 CMake 的 Luca 运行时选择测试 1 项通过。Android 配置测试未构建 APK。

- Batches 11–13（AetherLuca `fb82750`）macOS arm64 Release 定向检查：核心构建 20 项（18 通过，`luca-original-resources` 和 `luca-original` 跳过，含 `Stage` `quake`/`customMove`/`stopMotion` 生命周期与三版 `profiles` 回归）、媒体构建 26 项（24 通过，2 跳过）、主仓 `out/luca-native`（仅启用 `LUCA`、`BUILD_NATIVE_HOST=ON`）`54/54` 通过。
- Batch 10（AetherLuca `cc11f2c`）macOS arm64 Release 定向检查：核心构建 20 项（18 通过，`luca-original-resources` 和 `luca-original` 跳过，含 `Stage` `swap`/`nega`/`saturation`/`crop` 像素断言及跨配置视觉指令回归）、媒体构建 26 项（24 通过，2 跳过）、主仓 `out/luca-native`（仅启用 `LUCA`、`BUILD_NATIVE_HOST=ON`）`54/54` 通过。`luca-inventory` 五款实库全部 `undecoded_visual=0`（AIR 0 / Harmonia 86 / Kanon 3 / LOOPERS 418 / RB 274）、`undecoded_imageload=0`、`undecoded_fades=0`、`undecoded_motion=0`、`undecoded_sound=0`。
- Batch 9（AetherLuca `fac4a23`）macOS arm64 Release 定向检查：核心构建 20 项（18 通过，`luca-original-resources` 和 `luca-original` 跳过）、媒体构建 26 项（24 通过，2 跳过）、主仓 `out/luca-native`（仅启用 `LUCA`、`BUILD_NATIVE_HOST=ON`）`54/54` 通过。`luca-inventory` 五款实库：`AIR`（11487/0）、`Harmonia`（1060/764）、`Kanon`（10004/0）、`LOOPERS`（3661/1635）、`RB`（20896/24770）全部 `undecoded_imageload=0`、`undecoded_fades=0`、`undecoded_motion=0`、`undecoded_sound=0`。`differential.py diagnose` 复测：`AIR seen163` `rc=0, status="choice"`（step 241, 324 帧采样, 83 条消息），`Kanon seen050` `rc=2, status="step_limit"`（step 2000, 2073 帧采样，正在播放 `Kanon_OP.webm`）。
- Batch 8（AetherLuca `5dde976`）macOS arm64 Release 定向检查：核心构建 20 项（18 通过，`luca-original-resources` 和 `luca-original` 跳过，含新增 CZ 锚点测试、`Stage` 锚点像素断言及 AIR `HAIKEI_SET`/staged fade 回归）、媒体构建 26 项（24 通过，2 跳过）、主仓 `out/luca-native`（仅启用 `LUCA`、`BUILD_NATIVE_HOST=ON`）`54/54` 通过。`differential.py diagnose` 复测：`AIR seen163` 仍至 `step 240, offset 9072 (op 40 SELECT: unsupported selection parameters)`（323 帧采样、83 条消息），`Kanon seen050` 仍至 `step 420, offset 10368 (op 119 MOVIE: unsupported MOVIE parameters)`（493 帧采样、73 条消息）。
- Batch 7（AetherLuca `c8d58b0`）macOS arm64 Release 定向检查：核心构建 20 项（18 通过，`luca-original-resources` 和 `luca-original` 跳过，含新增 `bootFlowTest`）、媒体构建 26 项（24 通过，2 跳过）、主仓 `out/luca-native`（仅启用 `LUCA`、`BUILD_NATIVE_HOST=ON`）`54/54` 通过。五款实库隔离空入口 `openRuntime` 冒烟（`script=""`, `scope="runtime"`）：AIR（1280×720，`logo=d63773598cc0` -> `title=3ae22d7a6411`）、Harmonia（1920×1080，`logo=30611a846229` -> `title=de4b70c7a4a3`）、Kanon（1280×720，`logo=d63773598cc0` -> `title=f33e92f9c929`）、LOOPERS（1920×1080，`logo=30611a846229` -> `title=950a3fb12b26`）、RB（1920×1080，`logo=9a4730beb632` -> `title=9c3ecae848e8`）全部 `newgame_handled=1, after_tick=running`。另：`Kanon.exe.unpacked.exe.i64` 打开报 `status 4`（旧库异常，待后续如需 Kanon 静态分析时基于未打包 EXE 重建临时库）。
- Batch 6（AetherLuca `35141dc`）macOS arm64 Release 定向检查：核心构建 20 项（18 通过，`luca-original-resources` 和 `luca-original` 跳过，含 `luca-bench-replay`、`luca-startup`、`luca-dialogue`、`luca-diff-harness`），媒体构建 26 项（24 通过，2 跳过），主仓 `out/luca-native`（仅启用 `LUCA`、`BUILD_NATIVE_HOST=ON`）`54/54` 通过（含更新后的 `luca-host-test` 原生窗口像素与点击推进校验）。实库隔离 `runtime` vs `vm` 60 Hz 校验：`AIR seen163`（step 61, 1280×720）`top_diff=0, bot_diff=222696`，`Kanon seen050`（step 155, 1280×720）`top_diff=0, bot_diff=484341`，两者首击完成逐字展开、次击推进。同步修正 `tests/differential.py` 3 项假设 `runtime` 会在 `op 36` 硬停的旧用例（改用 `flags=16` 或验证 `status=message`）以及 `tests/dialogue.cpp` 选项间隙命中坐标。
- Batch 5（AetherLuca `1001f36`）macOS arm64 Release 定向检查：核心构建 20 项（18 通过，`luca-original-resources` 和 `luca-original` 跳过），媒体构建 26 项（24 通过，2 跳过）。`differential.py diagnose` 复测：`AIR seen163` 推进至 `step 240, offset 9072 (op 40 SELECT)`（83 条消息、323 帧采样、154 次绘制等待、1 次音频等待）；`Kanon seen050` 推进至 `step 420, offset 10368 (op 119 MOVIE)`（73 条消息、493 帧采样、222 次绘制等待）；`Harmonia 届けたいメロディー_00章` 跨章至 `step 4791, script 2 offset 236 (op 124 task 2)`（58 条消息、4547 帧采样、15 次成对装图等待）；`LOOPERS` 与 `RB` 仍停在 `Light_disp` 与 `Mayohiga`。新增合成测试覆盖 10 类 `$` 控制码、`Continue` 空 flush、`MESSAGE_CLEAR`/`MESSAGE_WAIT`、`CLOSE_WINDOW`（0-arg/-1/-2+keepFlag）、`LOG_BEGIN`/`LOG_END` 及旧 `differential.py` 标志位测试更新（`3,5,9,10` 放行，`16,0x8b` 拒绝）。

- Batch 4（AetherLuca `e203a02`）扩展 `luca-inventory` 覆盖 38/54/65/92/106 及 AIR 137 共 16725 处静态负载并复核 `undecoded_motion=0`、`undecoded_fades=0`、`undecoded_sound=0`（`luca-original-resources` 带 `LUCA_LIBRARY` 复测 `complete=0 incomplete=5`）；同步补记 Kanon `FADE` 写入路径（`195DF0`/`1EF2E0`）与五款运动/停止指令静态入口表。主仓 `out/luca-native`（仅启用 `LUCA`、`BUILD_NATIVE_HOST=ON`）重建并通过 `54/54` 项宿主/探测/路由测试。
- Batch 3（AetherLuca `8604986`）macOS arm64 Release 定向检查：核心构建 20 项（18 通过，`luca-original-resources` 和 `luca-original` 跳过），媒体构建 26 项（24 通过，2 跳过）。`differential.py diagnose` 复测 AIR `seen163` 推进至 `step 65, offset 1550, opcode 41 CLOSE_WINDOW`（`dispatches=271`, `writes=83`, `acknowledgements=3`, `frame_samples=67`, `draw_waits=60`, `audio_waits=1`）；Kanon `seen050`（`step 172, offset 2880, opcode 41`）和 LOOPERS（`step 1, offset 56, task 2 Light_disp`）与前批一致。合成测试覆盖 AIR `HAIKEI_SET` 无切换/低 ID/切换拒绝/守卫 26021/非空负载与 RB `DRAW_WAIT(10, 8)` 手动跳过/自动等待/非法标志及跨配置拒绝。
- Batch 2（AetherLuca `ee9dc91`）macOS arm64 Release 定向检查：核心构建 20 项（18 通过，`luca-original-resources` 和 `luca-original` 跳过），媒体构建 26 项（24 通过，2 跳过）。`luca-original-resources` 带 `LUCA_LIBRARY` 复测 `complete=0 incomplete=5`，五款实库全部 `undecoded_fades=0`（合计 20142 条）。隔离 VM 逐条执行实库 RB 35 条扩展 `FADE`（34 条普通脚本 + 1 条下划线脚本，`noSkip=6`、`autoRemove=29`）与 4 条分组 `FADE`（`kind=255, slot=4`）全部正常完成。合成测试覆盖分组截断乘算、转场冻结分组透明度保存、分组移除复位、拒绝分组 `autoRemove`、RB 槽位边界及 v19 保存/拒绝 v18。
- Batch 1（AetherLuca `ef3fad5`）macOS arm64 Release 定向检查：核心构建 20 项（18 通过，`luca-original-resources` 和 `luca-original` 因缺原版录制或未完整配对跳过），媒体构建 26 项（24 通过，2 跳过）。`luca-original-resources` 带 `LUCA_LIBRARY` 复测 `complete=0 incomplete=5`，与上批一致。隔离 VM 逐条执行实库 Harmonia 57 条（`noSkip=13`、`autoRemove=16`）与 LOOPERS 38 条（`noSkip=5`、`autoRemove=2`）扩展 `FADE` 负载全部正常完成并生成可见轨道。合成测试覆盖延迟 `autoRemove` 跨检查点不复活、非零目标保留、覆写取消、v18 保存重入与拒绝 v17。
- 隔离执行实库负载（前批基线）：Harmonia 30 处请求对应 15 对图像，冷缓存重入和热缓存直接执行均未误写鉴赏标志。LOOPERS 的 2 条设时和 15 条等待组成的独立序列共 3872 个逻辑步，其中 3871 步阻塞。两版 64 条零控制延迟淡入淡出在合成单像素场景中核对了 6704 次轨道和 RGBA 采样。这些检查不代表原版实际画面、载入耗时或剧情可达性。
- Harmonia、LOOPERS 和 RB 的私有 v19 检查点均可保存并重载。将版本标记改为 v18 并重新计算 FNV-1a 64 位校验值后，三版均拒绝载入。原生存档互通仍未验证。

- 五款安装的 503 个场景共 563353 条静态指令。独立读取器核对了指令边界与编号、196714 条消息和日志的原始字段，以及 30579 处原始 61、62、111、113、122、124、134、135 的负载。消息槽逐场景对应 `_arflag`。2881 个任务调用点中有 2281 个未解码。
- 14681 个音频调用的负载布局已覆盖，包括 Harmonia 9 个、LOOPERS 7 个扩展音效请求。16 处都引用双声道素材，8 处绕过包内增益，2 处延迟起播。候选 VM 已逐条核对起播时刻和增益。详见[音频证据](packages/AetherLuca/plans/001-lucasystem-audit.md#扩展音效与资源增益)和[实库停点](packages/AetherLuca/plans/001-lucasystem-audit.md#当前可复现的停止点)。
- 合成差分覆盖两像素逐帧核对、输入、独立淡出、同 ID 重播、双轨交接、静音恢复、音效截止、等待与读档。五库选定场景中未见非零音乐起播延迟或音效播放时限。原版实际调度、设备输出、原生存档和窗口仍待配对验证。
- 五款空入口均报告启动歧义。显式入口下 Harmonia 和 Kanon 的隔离宿主读到 1280×720 首帧。Harmonia 诊断 VM 在图像指令 135 重入后停在脚本 1 偏移 238 的 `LOG_BEGIN`。AIR 诊断 VM 越过 137 并在确认 3 条消息后停在脚本 1 偏移 1550 的 `CLOSE_WINDOW`（41）。Kanon 诊断 VM 确认 16 条消息后停在窗口关闭。LOOPERS 和 RB 分别停在 `Light_disp` 和 `Mayohiga`。
- 三份启动日志的挂载记录与本地包头给出 14980 个图像 ID 归属。RB 共有 171 个 ID 被后加载的有效行覆盖，2930 个空槽保留旧归属。1925 行图像记录含 1129 条具名请求、762 条相邻短名、18 条包内未命中的短名、13 条可核对内置色值的纯数字和 3 条 `data/65000`。18 条短名及 3 条 `data` 记录的最终结果未验证。LOOPERS 缺独立字体包，Kanon 与 Harmonia 缺日志。五款的完整资源核对和独立运行差分仍未通过。

## 历史任务清单（已由上方验收标准取代）

以下勾选只保留旧实现的开发记录。已经删除的功能及其测试不计入当前覆盖率。

- [x] P0a 从 main 新建分支和独立的私有库，版本管理计划与规范。
- [x] P0b 用 CMake 和可选 vcpkg 工具链构建静态核心、C API 和 Provider。测试创建、失败释放、重开和多实例。验证关闭开关、仅 Luca 无 KRKR2、Native Host 和 Godot 扩展链接。
- [x] P1a PAK 按名称及 ID 惰性读取、补丁优先级、缓存预算。验证截断、越界、4 GiB 以上位置和重复访问。
- [x] P1b 识别安装根与 base，校验 PAK 和脚本。联测 N2System 反例、库导入和启动选择。
- [x] P1c CZ0–4、LZW、调色板、差分、表情合成、字体。逐像素检查原创样本和解压限制。
- [x] P2 针对各游戏指令表实现字节码、表达式、变量、调用栈、消息、选项和等待。无界面工具验证 60 Hz 轨迹、分支和未知指令位置。
- [x] P3 RGBA8888 分层混合、移动缩放转场、位图和 FreeType 多语言排版、对话框及输入。宿主内验证真实首帧、对话、选择、暂停恢复、重开和触摸。
- [x] P4 BGM、语音、音效、WebM/VP9、MVT。验证音量、循环、淡变、同步、跳过和结束回调。
- [x] P5 菜单、设置、版本化存读档、快速存取、历史、回滚、已读、自动、快进与鉴赏。验证跨会话恢复及损坏存档。
- [x] P6 按用户调整后的范围，以 Android 真机阶段性验证收尾。其他平台不再追加测试，已有容器、兼容层和模拟器结果仅作参考。

## 历史进度、问题与提交

本阶段以主仓 `a9e19d3d`、私有运行时 `81d3b54` 收尾。PKR110 已验证核心、音视频、字体、存读档及独立 Godot 合成场景的系统触控。临时应用和设备测试目录已清理。完整应用内实库通关、一小时等时长运行和岛王饲料扣除时机未验证。下方保留各批次的原始验收范围和限制。

- [x] 桌面 `luca-bench-replay` 回归（上一主仓 `354b4975`，私有提交 `81d3b54`）。macOS arm64 音视频版、纯核心 Release 各通过 1/1。两套配置在加速和 60 Hz 模式下各运行 60 步，均为 21 条消息、10 次选择、10 次重开、51 次更新和 9 次空闲，解码得到 96×96 RGBA 共 36864 字节。定时循环分别为 1004.26 和 1003.4 ms，均无超时。Windows、Linux 原生环境及 iOS 真机仍待验收。

- [x] `luca-bench` 和 `android_verify.py` 支持 `--paced`（私有提交 `c7d4c71`）。逐步按 60 Hz 调度，统计超时步数和最大延迟。96×96 合成故事在 PKR110 和 macOS 上分别用加速和定时模式运行 120 步，均为 41 条消息、20 次选择、20 次重开。PKR110 定时循环 2000.09 ms，0 步超时，更新帧中位 0.346 ms、p95 1.368 ms，峰值 4726784 字节。Android 脚本另跑 60 步用时 1000.17 ms，跨进程分支为 104 和 130。macOS 暂停进程 100 ms 后记录 5 步超时，剧情计数一致。短时验证未覆盖一小时持续运行或屏幕呈现帧率。
- [ ] 岛王脚本变量 6061 为放置界面返回值，6062 和 6063 分别统计未放置和尝试超限后的对话次数。[原版玩家记录](https://candysleet.hatenablog.com/entry/2018/07/06/020233)提到在不同地点使用同一种饲料，尚缺 RB 同一晚放置、撤回和次晨结算前后的库存对照。

- [x] Android 图形宿主（主仓 `12359657`，私有提交 `e2948ff`）。PKR110 的独立 Godot 4.7.2 测试包使用 OpenGL ES 3.2 和合成故事。菜单、暂停恢复、快速存档、销毁重建和读档通过，选项帧哈希 1401334820。两次冷启动的 Activity TotalTime 为 581 和 292 ms。系统触控注入第一行到偏移 104、哈希 2404080084，第二行到 130、哈希 1292822273。三个画面哈希均与 macOS 无界面运行一致。已核对手机截图并卸载独立测试包。未测手指实际操作、完整 Aether 应用或商用游戏在 Android 图形宿主内的启动。

- [x] Android 真机复测可选 `--media VCPKG_INSTALLED_DIR`（上一主仓 `6baeaf0b`，私有提交 `e2948ff`）。PKR110 静音及媒体两种模式分别通过 14 项核心检查、跨进程分支 104/130、120 tick 和 20 次重开，均已清理临时目录。媒体模式使用 FreeType 和 AAudio，额外通过 Vorbis、WebM 及长音尾，后两者分别为 497 和 792 ms。
- [x] Ubuntu 24.04 arm64 容器无媒体 Release，会话、五配置、存档、舞台、播放器、跨进程续跑 6/6。96×96 合成 1200 tick、200 次重开，首帧 0.36 ms，更新帧中位 0.042 ms、p95 0.089 ms、最大 0.208 ms，解码 0.023 ms，峰值 4292608 字节。MinGW x86-64 静态链接的会话、舞台、存档、播放器和五配置测试在 Ubuntu amd64 容器 Wine64 中通过，存档分支 104/130。Wine 初始化缺 32 位 rundll32。两者均为虚拟化环境，Windows、Linux 和 iOS 真机验收仍缺。GitHub Actions 在 `815f95d` 仍因账单限制未执行步骤。
- [ ] RB 岛王实库核对到 23 处初始化，放置任务另有 3 种参数并按变量 6061 分支。次晨捕获按 1 至 10 循环检查，区分未设置、未捕获和捕获成功。[RB 玩家记录](https://shanxdl.hatenablog.com/entry/2020/08/02/164507)与[攻略](https://2dfan.com/topics/11504/page/21)支持跨周目继承。未确定放置、撤回或结算时是否扣除饲料，暂不模拟扣除或捕获结果。

- [x] Android 原生音视频及输入（上一主仓 `a4ec323`，私有提交 `815f95d`）。PKR110 上首次启用音视频时 SDL 3.4.18 缺少启动信号，补信号和应用名后 dummy 能打开，默认驱动仍在 Java 音频线程初始化时崩溃。改用 [NDK AAudio](https://developer.android.com/ndk/guides/audio/aaudio)（Android API 26+，NDK 28.2，Apache-2.0 头文件），FFmpeg 补链 Iconv。Android arm64 Release Native Host 和 Godot 扩展链接通过。
- [x] PKR110 真机使用系统音频输出，Native Host、位图及 FreeType 字形、播放器、Vorbis、WebM 和长音尾 6 项通过。普通片段 12 帧、48000 个交错采样、487 ms，长音尾 3 帧、76800 个采样、796 ms，两者排队峰值均为 13776 个采样。已测暂停、跳过、连续影片、自然结束回调、缩放后取消及点击菜单、重建读档选项。已删除设备测试目录。macOS SDL dummy 媒体检查 6/6 及 Native Host 通过。指针由原生接口注入，未安装 APK、未测物理触屏、扬声器声学同步或音频设备切换。

- [x] Android 原生复测入口（上一主仓 `601189cf`，私有提交 `bbf4c2a`）。`python3 tools/android_verify.py --serial SERIAL --ndk NDK_DIR` 使用临时构建和原创样本。PKR110 实测 14 个程序通过，两个进程从同一选择点分别到达 104、130，1200 tick 重开 200 次。正常退出及主动触发退出码 17 后均确认已删除设备临时目录。未安装 APK。

- [x] Android 真机原生核心（上一主仓 `6a0aa776`，私有提交 `af2dbcc`）。PKR110，Android 17 API 37，NDK 28.2 arm64 API 26 Release，无音视频、无 FreeType。优化前通过 14 个原生测试程序，合成样本跨进程分支 104/130。216000 个加速 tick、36000 次重开、72001 条消息，用时 20.35 秒，峰值 7114752 字节。RB 指定章节仅临时重打包所需 7 个资源包，选择点 320，跨进程分别到达 506/924，优化后复验存档分支及旧槽第 2 项。手机临时目录和本地重打包副本均已删除。未安装应用，未测 Android 图形宿主、音视频或触屏。
- [x] 交叉淡化在输出独占时复用画布，短时长逐字节混合改为精确整数乘法。合成覆盖 65536 个通道值组合、保留帧、时长 255/256/257 和长转场。优化后 Android 舞台、五配置和对话测试通过，macOS 音视频、无音视频 ASan/UBSan 各 6/6。真机同一 RB 章节各测 90 帧，中位 13.54→1.36 ms，p95 153.27→19.50 ms，总耗时 2434.78→1259.84 ms。首次可读帧 52.84→279.42 ms，最大帧耗时 248.91→288.10 ms，BGCG 184 解码 5.92→11.56 ms，峰值 114368512→114507776 字节。两次单样本存在波动，首帧与长尾仍需分析。
- [x] iOS 27.2 arm64 模拟器，优化前 `32769ed` 的会话、五配置、播放器、舞台和存档 5 项原生测试通过。RB 指定章节 90 tick，首次可读帧 37.39 ms，中位 12.61 ms，p95 23.21 ms，峰值 121421824 字节，BGCG 184 解码 4.22 ms。已移除临时模拟器。iOS 真机、Windows 和 Linux 运行仍未验收。[Actions 48976799933](https://github.com/AetherKiri/AetherLuca/actions/runs/48976799933) 仍因账单限制未启动任何步骤。

- [x] 五款游戏的 VM 基础行为、播放器和媒体（上一主仓 `4f6770d3`，私有提交 `32769ed`）。五种配置的合成脚本验证 60 Hz、调用、条件、等待、消息及未知指令位置。实库 AIR 238 tick、83 条消息到 9072，选 0/1 后分别到 10662/9272。Kanon 片头 4607 帧，10694 tick、126 条消息后到 14070。LOOPERS 第一章 1821 tick、125 条消息后正常返回。Harmonia 从默认入口经开场到 01 章 120632，10572 tick、744 条消息。随后接入 FULLQUAKE_ZOOM，7 组实库参数分别嵌入隔离脚本通过，未重跑完整章节。飘雪、沙尘、光效、震动及部分音量映射为推断，不代表完整游戏通关或与原作一致。
- [x] 播放器菜单支持右上角触控、M 或 Esc。H 打开历史，A 切换自动，S 切换快进，遇选项停止。玩家设置、已读、图片及音乐解锁跨会话保留，支持选择存档槽和覆盖确认。已测损坏存档、空槽、回滚、暂停、跨会话恢复、位图与可选 FreeType 字形。Godot 4.7.2 headless 经指针进入设置并返回，默认启动 17 张开场图、14 条消息后四分支回滚及重建读档哈希 3075740180。指定分支键盘/指针/重开三次通过。Native Host 合成及扩展链接通过。触控为注入事件，未测物理触屏。仍有静态 SDL3 重复类及 macOS 部署版本警告。
- [x] macOS arm64 音视频与 FreeType 针对性检查 18/18、无音视频 ASan/UBSan 13/13。合成实时 WebM 及音频长尾、暂停、跳过、连续影片、自然结束单次回调通过。实库 RB MVT 701/708 各 10 tick 更新 5 次，音频排入 39552 个采样。SDL dummy 不验证实体扬声器的同步。快照 v15 保存镜头和转场进度，旧格式起始偏移编码兼容。饲料类型 22 和脚本 VOLUME 渐变、已获饲料首次补发已有合成回归，跨周目规则参考 [RB 攻略](https://2dfan.com/topics/11504/page/21)。
- [ ] P6 `luca-bench` macOS 新进程直接启动 RB 指定章节 90 tick，打开 7.99 ms，首次可读帧 49.79 ms，更新帧中位数 10.14 ms、p95 13.57 ms、最大 87.71 ms，峰值 137641984 字节。内存中的 BGCG 184 解码 2.24 ms。96×96 合成样本 216000 tick、36000 次重开，用时 35.29 秒，峰值 12845056 字节。未做等时长实机长跑。Android NDK 28.2 API 26 和 iOS 15 arm64 核心编译通过，Zig 0.14.1 链接 Linux 和 Windows x86-64 会话测试。四个目标平台未运行。Android 无已连接设备，iOS 真机已断开。上批 [Actions 48971656051](https://github.com/AetherKiri/AetherLuca/actions/runs/48971656051) 因账单限制未启动，五项均为零步骤。
- [ ] 岛王教学和手册确认夜间设置、次晨检查、初始最多 2 个放置点。放置、捕获任务和实际消耗时机尚未验证。其他待核对项包括 MVT 时间点恢复、乒乓球和五款游戏的后续专用演出。

- [x] P1 资源与路由（上一主仓 `ef1a88dd`，私有提交 `01904e9`、`9ff2bab`）。PAK 按明确顺序惰性打开，稀疏槽向后查找，按名称及 ID 共享有界缓存。图片及音频支持散装补丁，同包查找表情底图。未将 SCRIPT2 自动当作补丁。合成验证 4 GiB 以上偏移、损坏记录、缓存逐出、CZ0–4、两种 LZW、调色板、差分、三层表情及补充字形像素。源图上限 48 Mi 像素，画布上限不变。隔离实库核对 43 个包的首个有效条目及 42 幅超过旧限制的源图，未做全库逐像素对照。
- [x] 根目录内无关的 files 不再遮挡有效 base/files。库导入保留标题依据并清除失效启动文件。原生探测、路由 6 例 792 断言及 Godot 启动项、N2System 反例通过。macOS arm64 音视频 14 项、无音视频 ASan/UBSan 11 项针对性检查通过，Native Host 合成回归及 RB 标题首帧通过。Godot 4.7.2 headless 隔离默认启动验证 17 张开场图、14 条消息、四分支、回滚及重建读档，选择帧哈希均为 1356495068。仍有 SDL3 类重复与部署版本警告。
- [x] RB 饲料查询与发放（私有提交 `9ff2bab`）。实库 28 处当前持有、4 处曾经获得查询。已知类型 20、21、23、29 按日志先后顺序确认一次，v12 存档分别记录持有及获取历史。SDL dummy 从第 21 槽续跑，16124 选 1 已通过 19444，10837 tick、968 条消息。16124 选 0 后在 16730 分别选 0、1，经 16904、18234，分别 10849/10842 tick、979/972 条消息。三条分支均到达 8 月 2 日上午 10118 地图，时段 3–8 跨会话一致，当前候选编号为 14、6、15、33、31。
- [ ] 继续跟踪 8 月 2 日地图及后续剧情。

- [x] 转场中途读档与回滚（上一主仓 `7491b364`，私有提交 `5544477`）。新存档在渐变、WIPE 和 AllOut 期间保留当前画面与剩余进度，转场结束后仍写 v9 或 v10。旧档无法补回未保存的转场。macOS arm64 音视频 Release 与无音视频 ASan/UBSan 的会话、舞台、对话、地图、存档及跟踪检查各 6/6 通过，实库双向遮罩通过。未重测 Native Host、Godot 和其他平台。
- [x] RB 实库 SDL dummy 快速推进到偏移 5478 的提示，再推进 3 帧存档。日英中三语各 2884 字节，新会话载入后各连续 16 帧 1920×1080 RGBA 逐像素一致，确认后均到达 5754。连续打断超过 8 层时暂不能存档，等转场完成后可恢复存档。未验证 MVT 播放相位及原作提示样式和时长。
- [x] 白羽路线从第 21 槽的两份副本以 `--continue --verify-maps --checkpoints DIR --resume 21 map:0 map:0 0 map:0 map:0 map:0 0` 续跑，时段 3–7 的 5 张地图跨会话还原一致。15776 选 0 后经过 15904，在 16124 遇到普通二选项，跟踪器按预期拒绝 `map:0`。追加 0 经 16282 到达 16730 的二选项，8942 tick、843 条消息。追加 1 经 18234 进入白羽 8 月 1 日下午，9428 tick、909 条消息。单独启动日常章节在 13268 正常返回，不能复现这两条路线。
- 修复前 16124 选 1 后，白羽 8 月 1 日下午在 19444 的 opcode 19 实际求值 `@エサを所持している` 并停止。

- [x] RB 内联提示与地图按编号续跑（上一主仓 `a2aeb29e`，私有提交 `240c1ac`）。实库核对 19 组携带三语文本的 TitleShowAnime、LOG_BEGIN 和 LOG_END。匹配的提示只确认一次，不授予称号。仅内联提示使用快照 v10，读档校验日志位置和状态。`luca-trace` 支持 `map:ID`，保留普通数字行号，遇到非地图选择或缺少目标时报告位置并停止。合成测试覆盖稀疏编号、错位输入、回滚、读档和错误状态。macOS 音视频 15/15、无音视频 ASan/UBSan 12/12、Native Host 通过。Godot 扩展链接成功，仍有 macOS 27.3/27.2 部署版本警告。
- [x] RB 实库 SDL dummy 从第 21 槽副本以 `--continue --verify-maps --checkpoints DIR --resume 21 map:0 map:0 0 map:0 map:0 map:0` 续跑，7 月 30 日下午至 8 月 1 日下午的 5 张地图均跨会话还原。越过白羽章节偏移 5348，续跑 8934 tick、837 条消息后到达偏移 15776 的二选项。两份独立存档副本分别选 0 和 1，首条分支消息位于 15904 和 18234。白羽 8 月 1 日下午独立入口正常结束，1469 tick、118 条消息。
- 修复前，背景渐变期间读档会直接显示终帧。实库偏移 5478 提示中途读档，快速推进时前 6 个采样帧存在差异。等前一条消息的背景渐变结束后再进入提示，日英中三语各连续 8 帧跨会话像素一致，确认后均到达 5754。

- [x] 选择点续跑和逻辑短路（上一主仓 `8c099168`）。`luca-trace --checkpoints DIR` 将实际选择点保存到游戏树外的专用目录，`--resume SLOT` 从原选择继续。`&&` 和 `||` 对不需要求值的右侧仍校验语法，实际调用未知函数仍报错。合成验证两分支续跑、目录保护、错误槽位、嵌套表达式与异常输入。macOS 音视频 15/15、无音视频 ASan/UBSan 12/12、Native Host 通过，Godot 扩展构建成功。iOS、Android 核心静态库编译成功，Linux、Windows x86-64 使用 LLVM 重新归档后链接会话测试，均未在目标平台运行。
- [x] RB 实库 SDL dummy 从头经过 21 次选择、4940 条消息，7 月 29–30 日四张地图跨会话核对通过。短路修复前在 7 月 31 日偏移 150762 停止。修复后从第 21 槽选索引 3，续跑 2864 tick、283 条消息，抵达偏移 4950 的 7 月 31 日上午地图，9 项跨会话恢复一致。该路线 `#139` 为 0，实际启用岛王后的饲料查询尚未实现。按用户要求暂停于此。

- [x] RB 双参数 AllOut（上一主仓 `519592a7`）。以显示帧为源，按 0/255 推断黑白目标，清除旧层、镜头与特效，沿用 WAIT 和点击结束转场。音乐、音效仍按脚本独立控制，颜色与原作待对照，额外参数继续报错。合成验证 90 帧中间亮度、暂停、跳过、到期、零时长及后续 DRAW 无前景残留。音视频 14/14、无音视频 ASan/UBSan 11/11、Native Host 通过，扩展构建成功。下一步验证白羽路线从 7 月 29 日进入 30 日。

- [x] 地图标签消歧（上一主仓 `2eb1af18`）。同一时段重名时附加原始目的地编号，补充特殊时段的角色标签。实库 27 个时段、206 个候选目标在日英中三语下均无空白或重复标签。合成验证换序后标签稳定。macOS 音视频 14/14、无音视频 ASan/UBSan 11/11、Native Host 通过，扩展构建成功。编号是临时标识，具体地点和开放条件待核对。下一步验证实际跨会话地图恢复和后续脚本。

- [x] 地图读档校验（上一主仓 `03aa6242`）。C ABI 暴露时段和原始目的地编号。`luca-trace --continue --verify-maps` 在独立会话恢复地图并核对位置、时段、所有选项及整帧像素。合成覆盖跨实例恢复、编号 0、稀疏编号和回滚，音视频 14/14、无音视频 ASan/UBSan 11/11、Native Host 通过，扩展构建成功。下一步验证真实地图恢复并区分重复标签。

- [x] RB 地图分支与存档（上一主仓 `7c330d93`）。按时段读取 CALL/FARCALL 分支，排除访问计数和重试项，选择后由 VM 执行原脚本。合成验证稀疏编号、嵌套条件、点击、回滚、读档和错误跳转，音视频 14/14、无音视频 ASan/UBSan 11/11，Native Host 通过，扩展构建成功。实库静态检查 27 个时段、206 个候选目的地的首个调用目标。当前是列表，地点开放条件、特殊时段标签及原版地图布局待核对。下一步验证上午、下午实际跳转和地图恢复。
- [x] 跨日跟踪版从默认入口选 16 次（第 11 次选 1，其余选 0），片头从 tick 47283 到 55466，解码 4088 帧与 ffprobe 一致，随后 55646 显示 0729。56511 tick、4337 条消息、4 条记录、2 首音乐后停于首张地图的 118。SDL dummy 加速跟踪，未验收音画同步。

- [x] 跨日和影片跟踪（上一主仓 `25f40fee`）。C ABI 可查询日期卡、全屏影片状态与解码帧数，跟踪预算提高到 12000 条消息并保留 108000 tick 上限。合成视频自然结束 12 帧、跳过 1 帧、暂停不增帧。音视频 13/13、无音视频 ASan/UBSan 10/10、Native Host 通过，扩展构建成功。独立 ffprobe 解码实库英文片头 4088 帧。下一步核对默认路线片头与 7 月 29 日入口。

- [x] RB 音乐鉴赏标志（上一主仓 `58b94203`）。按系统标志脚本确认 SETBGMFLAG 的默认解锁与显式清除。32 位 ID 独立保存于玩家可写目录，支持 C ABI 查询。合成验证去重、回滚、跨会话读旧档、目录隔离及损坏文件。音视频 13/13、无音视频 ASan/UBSan 10/10、Native Host 通过，扩展构建成功。7 月 28 日独立入口三次选择 0 正常结束，10886 tick、1117 条消息、1 条记录。下一步从默认入口跟踪换日和片头，鉴赏界面待实现。

- [x] 短格式 MOVE（上一主仓 `1ce92503`）。只带横坐标的 11 字节参数保留原纵向轨迹，支持层和分镜组。合成验证两轴中途读档和不完整纵坐标诊断。macOS 音视频 13/13、无音视频 ASan/UBSan 10/10、Native Host 通过，扩展构建成功。下一步接入音乐解锁并跟踪跨日播放。

- [x] RB 事件插图（上一主仓 `27cc3b02`）。支持背景类 IMAGELOAD 模式 4，使用 FADE 和 EVSCROLL 叠加变暗遮罩及居中插图。核对实库 74 对指令。合成检查透明像素、居中和移除后的画面。音视频 13/13、无音视频 ASan/UBSan 10/10、Native Host 通过，扩展构建成功。待核对原作排版。下一步处理片头前的音乐标志并延长跨日跟踪。

- [x] 白色渐变（上一主仓 `a1cb5563`）。RB 53 处 BMODE 3 均作用于白色层，按透明度向白色渐变，允许对话期间单独显示与移除。合成检查三类层的中间像素、存档、移除及待绘制背景隔离，其他来源仍停止诊断。混合曲线待原作对照。音视频 13/13、无音视频 ASan/UBSan 10/10、Native Host 通过，扩展构建成功。下一步接入 SETBGMFLAG 和跨日跟踪。

- [x] 消息确认（上一主仓 `f39034ce`）。实库三处无参数 MESSAGE_WAIT 均紧跟消息，合并为一次确认，保留消息位置作为存档恢复点。合成验证两种指令头、原地读档、确认后的 18 帧等待和孤立指令诊断。音视频 13/13、无音视频 ASan/UBSan 10/10、Native Host 通过，扩展构建成功。7 月 28 日独立入口前两次选 0 后 6526 tick、690 条消息，在 110448 遇到 BMODE 3，下一步验证白色层渐变。

- [x] RB 乒乓球邀请（上一主仓 `95875afc`）。称号版默认入口十次选首项后到达 7 月 27 日 169886，31608 tick、2388 条消息、3 条记录。GraphicDialog 已支持已知邀请格式和三语选项，使用自绘选择界面。合成验证同一存档两条路径、无效参数和非法检查点拒绝后仍可选择。音视频 13/13、ASan/UBSan 10/10、Native Host 通过，扩展构建成功。独立章节接受邀请后在乒乓球脚本偏移 24 的 TableTennis(0) 停止，尚未实现比赛。下一步验证拒绝分支及跨日流程。

- [x] RB 称号与提示（上一主仓 `e2f13da5`）。按变量 6001 实现授予和撤销，支持 TitleShowAnime 的基础格式及其三语日志，快照 v9 保存称号和提示进度。12 帧滑入及排版为近似。合成验证授予、撤销、回滚保留玩家记录、途中读档逐像素一致。音视频 13/13、无音视频 ASan/UBSan 10/10、Native Host 通过，扩展构建成功。下一步核对默认入口和 7 月 27 日的 GraphicDialog。

- [x] 音频等待跟踪（上一主仓 `b3423248`）。C ABI 报告等待状态，跟踪工具仅在音频等待时按单调时钟推进，每段等待上限 120 秒。音视频 13/13、无音视频 ASan/UBSan 10/10、Native Host 通过，扩展构建成功。记录版从 RB 默认入口连续十次选首项跨至 7 月 27 日，28279 tick、1959 条消息、2 条记录，停在称号脚本偏移 24 的 `@set_syougou()`。下一步实现称号状态与提示。

- [x] SE_WAIT（上一主仓 `3c5b5a85`）。脚本按指定通道等待，画面和音频继续更新。合成循环、淡出、通道隔离、暂停恢复、空闲和截断输入检查通过。音视频 13/13、ASan/UBSan 10/10、Native Host 通过，扩展构建成功。下一步验证 7 月 27 日图形对话框。

- [x] RB GetRecord（上一主仓 `8d2827d4`）。宿主可写目录按游戏身份保存带校验的记录，独立跟踪仅保留会话内解锁，新增 C ABI 查询。合成验证去重、回滚保留、重开、隔离、损坏文件与目录保护。音视频 13/13、ASan/UBSan 10/10、Native Host 通过，扩展构建成功。单独启动识的 7 月 26 日首项分支共 130 条消息、0 条记录，前序变量 408–411 影响解锁。岛王脚本的两个特殊负参数保留停止诊断，记录展示界面待实现。下一步验证连续路线及 SE_WAIT。

- [x] 同帧叠加动作（上一主仓 `11c4a85e`）。RB 在同一立绘连续调用预设 20 和 26，按双轴短动作近似处理。合成验证两轴位移、逐帧恢复、归位和拒绝将内部组合值当作脚本参数。音视频 13/13、ASan/UBSan 10/10、Native Host 通过，扩展构建成功。下一步处理按通道等待 SE 结束。

- [x] 分镜组与裁剪（上一主仓 `295389d6`）。按图层组叠加移动轨迹，解析 `_scissor_trianglelist` 中共用两条水平边的双三角形。通过边框与脚本坐标推断编号偏移 12，24 个区域均可解析。快照 v8 保存分组轨迹和裁剪区域，合成测试覆盖移动中途读档、斜边裁剪和移除。音视频 13/13、ASan/UBSan 10/10、实库遮罩和 Native Host 通过，扩展构建成功。排版待原作核对，下一步验证章节返回及跨日流程。

- [x] SCFlash（上一主仓 `dd9fd1d8`）。独立闪光画布与脚本、立绘、对话并行，支持 RGB、重复、暂停和快照 v7 恢复。根据实库参数推测上升和衰减时间单位为毫秒，合成位置和线性曲线待原作对照。原创双脉冲、色值、暂停、恢复和未知标志诊断通过。音视频 13/13、ASan/UBSan 10/10、Native Host 通过，扩展构建成功。下一步跟踪第三个选择后的特效层和裁剪指令。

- [x] RB PRIORITY（上一主仓 `f75b5958`）。根据实库中动态优先级与 IMAGELOAD 末字段的对应关系，同类先按优先级、再按槽号绘制，保留跨类顺序。合成验证两层重叠、同优先级、表情更新、重载和存档恢复。音视频 13/13、ASan/UBSan 10/10、Native Host 通过，扩展构建成功。遮挡方向待与原作核对，下一步验证 SCFlash。

- [x] 7 月 26 日动作预设（上一主仓 `d22086f3`）。增加短动作 4、5、7、22，循环动作 3、13 和镜头 202、204。依据脚本显式取消频率推断循环，位移和周期均为近似。快照 v6 记录镜头种类，按 v5 相位恢复旧镜头。合成验证取消、短动作归位、恢复后连续 120 帧逐帧相同。音视频 13/13、ASan/UBSan 10/10、Native Host 通过，扩展构建成功。下一步核对 PRIORITY 的遮挡顺序。

- [x] 带坐标的 IMAGELOAD 模式 3（上一主仓 `2ddd999c`）。按用途区分全屏色层和居中立绘，合成字节码验证黑色覆盖、同层换图恢复中心锚点和未知模式诊断。音视频 13/13、ASan/UBSan 10/10、Native Host 通过，扩展构建成功。7 月 26 日独立入口首项推进 1069 tick、137 条消息，下一步处理 22478 的 CUSTOMMOVE 预设 4。

- [x] 章节首次 WIPE（上一主仓 `d77226fc`）。缺少前帧时使用逻辑视口与首个交叉淡化相同的透明起始画布，仍校验模式、遮罩和尺寸。合成验证两种方向、首中末帧和零时长。音视频 13/13、ASan/UBSan 10/10、实库遮罩和 macOS Native Host 通过。RB 独立启动 7 月 26 日可在 2140 选择第 1 或第 4 项，分别到达 2364、5936。第 1 项继续至 887 tick、135 条消息后停于 22192，下一步处理带坐标的模式 3 黑色层。

- [x] 静止帧通知（上一主仓 `744e5af7`）。Provider 按帧序号及尺寸变化报告新帧，macOS Native Host 通过无帧、首帧、静止帧和重复设置尺寸的回归。独立启动 7 月 26 日在 8 条消息后因 WIPE 缺少前一章画面停止，连续剧情不受此问题影响。

- [x] 换日任务（上一主仓 `06219791`）。按 MMDD 取游戏数字图集与背景并由后续 WAIT 控制显示，接受仅带长度字的结尾空字段。实际 0726 和 0727 两帧不同，具体排版待原作对照。macOS 音视频 Release 13/13，无音视频 ASan/UBSan 10/10，宿主及扩展构建通过。

- [x] 章节末尾音效停止（上一主仓 `3f595f22`）。无参数 SE 在全通道淡出后停止音效，合成音频及会话测试 2/2 通过，Native Host 与扩展链接成功。RB 默认入口 `--continue 0 0 0 0` 共 14875 tick、679 条消息，7 月 25 日执行 FARRETURN 回到主流程，在偏移 1172 的 DateEyeCatch 停止。未验证其他分支全程。

- [x] MOVCG 序列图与双轴缩放（上一主仓 `1e067ba2`）。按编号连续性选取帧，支持模式 5 及短格式 3，按 30 fps 估算播放速度，快照 v5 记录序列与双轴缩放。RB 实测 60 帧和 5 帧序列边界，合成检查循环和恢复。音视频 13/13、无音视频 ASan/UBSan 10/10，宿主和扩展构建成功。默认入口四次选 0 后 14875 tick、679 条消息，停在 112802 的无参数 SE。

- [x] 回忆场景（上一主仓 `6cbb57cf`）。按层设置 SEPIA 和 SEPIA_COLOR，支持可移动的黑白纯色层，快照 v4 记录色调。混色公式和 65000/65001 的含义由实库推断。macOS 音视频 13/13、无音视频 ASan/UBSan 10/10，宿主和扩展构建通过。RB 默认入口前三次选择 0 后 13666 tick、611 条消息，停在 101044 的 IMAGELOAD 模式 5。

- [x] RB 动作子集（上一主仓 `9d71fe49`）。角色 1/2 和全场 201 用近似曲线，0 取消，未支持预设仍停止。存档 v3 增加动作相位。音视频 13/13、无音视频 ASan/UBSan 10/10、宿主和扩展构建通过。默认入口选择 0 后 9700 tick、247 条消息，停在 41050 的 SEPIA_COLOR。未核对原作动作轨迹。

- [x] CZ0 索引图和 WIPE（上一主仓 `af027edd`）。原生解码 BGRA 调色板，按遮罩阈值执行正向和反向转场。实库 `luca-stage` 使用 RB 黑白背景及 `_MASK02`，中间帧边缘和中心分别为 255/0 与 0/255。方向和软边宽度仍需原作对照。音视频 CTest 13/13、无音视频 ASan/UBSan 10/10、宿主与扩展构建通过。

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
- 调色板和遮罩转场私有提交 `992f417`。
- RB 动作预设私有提交 `6b070a9`。
- 色调和纯色层私有提交 `8c1b609`。
- MOVCG 序列和双轴缩放私有提交 `fdd8fd6`。
- 章节末尾音效停止私有提交 `2dbf75e`。
- 换日画面与结尾空字段私有提交 `3a52809`。
- 静止帧通知私有提交 `6674718`。下一步验证首次 WIPE 的初始画布和章节入口。
- 首次 WIPE 私有提交 `5180503`。修复前默认入口连续五次选 0 也到达 7 月 26 日 22192，共 15821 tick、814 条消息。
- 模式 3 全屏色层和居中立绘私有提交 `7c46ec3`。
- 动作预设与快照 v6 私有提交 `a44f4e9`。RB 独立启动 7 月 26 日，偏移 2140、28994 各选首项，4211 tick、398 条消息后停于 72476 的 PRIORITY。
- 同类图层优先级私有提交 `2e8466b`。7 月 26 日独立入口连续三次选择首项，6032 tick、580 条消息后停在 80202 的 SCFlash。
- 并行屏幕闪光与快照 v7 私有提交 `d630e18`。
- 分镜裁剪和滑动组私有提交 `e0cb588`。
- 同帧动作私有提交 `6115277`。分镜版默认入口七次选首项进入识的 7 月 26 日分支，20515 tick、1198 条消息停于偏移 14746 的 GetRecord(216)。优先处理记录解锁。
- 7 月 27 日独立入口首项复测 6227 tick、628 条消息后停于 167376 的 SE_WAIT 通道 0。
- 玩家记录解锁与持久化私有提交 `2241b71`。
- 指定通道音效等待私有提交 `0a50b5d`。
- 高速跟踪 7 月 27 日在 628 条消息后耗尽 108000 tick 预算，通道 0 的实库音效为 48000 Hz、215040 个采样。下一步让跟踪工具在音频等待期间按实际时间推进，复测自然结束。
- 音频等待计时私有提交 `f8cd1b3`。SDL dummy 下 7 月 27 日独立首项等待 4600 ms 后自然恢复，6520 tick、645 条消息，停在 169886 的 GraphicDialog。
- 称号授予、撤销及本地化提示私有提交 `bf001c8`。
- 乒乓球邀请私有提交 `9cf14a4`。7 月 27 日独立入口在邀请框拒绝后进入 170060 的对话，8819 tick、1051 条消息后到达二选项。
- 消息确认私有提交 `ea7d759`。7 月 27 日独立入口 `0 1 0` 通过识分支的 7314，9315 tick、1258 条消息后到达二选项。
- 白色渐变私有提交 `1e44507`。7 月 28 日独立入口两次选 0 后 6617 tick、721 条消息，停于 114222 的 IMAGELOAD 模式 4。
- 事件插图私有提交 `8400bd6`。
- 横向 MOVE 保留纵向轨迹私有提交 `3e7b730`。
- 音乐鉴赏标志和跨会话存储私有提交 `e0ac239`。
- 跨日与影片跟踪私有提交 `df6e243`。7 月 29 日单独启动首段 55 条消息后在 8622 返回，后续地图调用由主流程发起。
- 地图目的地解析与存档私有提交 `7156ce8`。
- 地图跨会话校验私有提交 `72ffdaa`。
- 地图标签消歧私有提交 `4e73e61`。`72ffdaa` 从默认入口启用 `--verify-maps`，7 月 29 日上午 8 项、下午 9 项在独立会话还原，时段、偏移、文本、返回编号、整帧像素均一致。两次选白羽，19 次选择后累计 58204 tick、4551 条消息、4 条记录、2 首音乐，停在 26266 的 AllOut(0,90)。
- 双参数 AllOut 转场私有提交 `44009fe`，支持黑白目标及中途跳过。
- 选择点续跑和逻辑短路私有提交 `9a396ea`。后续可从第 21 槽复测白羽路线，续跑计数独立于从头跟踪。
- 默认入口 18 次选择的实库跟踪：7 月 29 日上午地图第 2 项进入白羽分支，剧情选择后返回下午地图（偏移 1318，9 项）。56887 tick、4393 条消息、4 条记录、2 首音乐。该次未启用跨会话对照。
- 7 月 28 日独立入口 `0 0 0` 已通过事件插图，9874 tick、1035 条消息、1 条记录，停在 161548 的 MOVE 参数读取。
- 7 月 26 日独立入口前三次选 0 后实测 8505 tick、874 条消息，到达新的三选项。
- RB 独立启动 7 月 26 日连续三次选首项，6866 tick、634 条消息后停于 87484 的短格式 IMAGELOAD。接下来处理分镜插图及其三角形裁剪表。
- 同批 Godot 4.7.2 headless 在隔离目录通过标题、17 张开场图、14 条消息、首选四分支、回滚与重建后读档，选择画面哈希均为 1356495068。仍有静态 SDL3 Objective-C 类重复警告。
- [x] RB 默认入口 `--continue 0 0 0 0` 实测跨入 7 月 26 日，15255 tick、699 条消息后到达四选项。无额外脚本覆盖，SDL dummy。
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

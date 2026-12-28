# 已验证游戏

[English](verified_games.md)

最后更新：2026-12-27

本文档记录已经用 AetherKiri 手动 smoke test 或 flow test 过的游戏。它是兼容性记录，
不代表每条路线、每个视频、每个插件路径或每个存档状态都已经完整验证。

## 验证级别

| 级别 | 含义 |
| --- | --- |
| 冒烟验证通过 | 游戏可以在对应平台导入、启动、渲染初始 UI，并响应基础输入。 |
| 流程验证通过 | 已手动检查命名流程，例如存读档、继续游戏或场景切换。 |
| 需要复测 | 游戏之前可以运行，但在引擎、渲染器、插件或 Web 文件系统改动后需要重新确认。 |

## 当前清单

| 游戏 | 已验证平台/构建 | 验证范围 | 结果 | 验证人 | 备注 |
| --- | --- | --- | --- | --- | --- |
| 死月妖花～四月八日～ 2.0.0.4（LiveMaker 3，中文补丁） | macOS arm64 Debug，Godot 4.7.2 | 首次存档检查并重启、动态标题、中文对白、原生会话存档与 Godot 会话读档、选项、姓名输入、历史记录、人物事典，完成咒杀篇前三个剧本并在资料库查看证件正反面 | 流程验证通过 | 本地 Godot 与原生程序测试、关键画面核对 | iOS arm64 模拟器和采用 16 KB 内存页的 Android 15 arm64 模拟器均通过独立原生程序进入标题、读取桌面存档并推进对白。未验证真机、扬声器输出及后续章节。 |
| 悠久のカンパネラ（Unity Mono） | iPhone 15 Pro，iOS Debug 10020 | 启动游戏、从标题页开始新游戏并推进对白 | 流程验证通过 | @akitaSummer | 启动后可直接点击标题菜单，无需先打开再收起控制中心。 |
| 夏色四叶草（Summer Clover，Unity Mono） | iPhone 15 Pro，iOS Debug 10015 | 在游戏库启动已导入的游戏 | 冒烟验证通过 | @akitaSummer | 开场画面和声音正常。此前 Unity 2020.3.48f1 播放器的画面被黑色背景遮挡。 |
| カノジョの妹のあざと誘惑～純愛なんてゴミですよ先輩～（SoftPal） | 独立 SoftPal QA 应用，日文版在 iPad mini（A17 Pro）真机验证，简体中文版在 macOS 和 iPad mini 模拟器验证 | 启动、存读档、历史记录、对话头像和流程图导航 | 流程验证通过 | SoftPal QA 真机与模拟器测试 | 已验证滚动、取消、跳转到开头和分支、选项高亮及读档后再次跳转。使用可选的 Kanoimo Lua 加载脚本，检查了 418 个不同的对白位置、中文选项以及日文和中文存档的读取。 |
| 爆乳人妻メード～癒され乳母孕ませの館～（SoftPal） | iPad mini（A17 Pro）上的 iPadOS，独立 SoftPal QA 应用 | 启动、存档、推进剧情、读档和打开历史记录 | 流程验证通过 | SoftPal QA 真机测试 | 读档后对话框保留原有颜色。76 个字符的对白分三行显示在框内，历史记录中也能找到该句。 |
| 告别清单（さよならのチェックリスト，Godot） | macOS arm64 Debug / Metal | 从原版游戏目录启动，关闭开场提示并调查门锁 | 流程验证通过 | Aether 游戏库实测及原生项目隔离测试 | Godot 4.5.1 原包可直接读取同目录的翻译表。操作说明与调查门锁的对白均显示中文。 |
| 初雪樱（はつゆきさくら，Siglus） | macOS arm64 Debug / Metal | 汉化存档读档后的立绘转场 | 流程验证通过 | 游戏实测与离屏 GPU 测试 | 推进十句剧情，确认焦点模糊和条纹转场中的新旧立绘顺序。十次转场或推进后的稳定画面均与参考一致。 |
| LoveHolic（KaGuYa） | macOS arm64 Debug / Metal | 汉化对白的位置、长句分页与快速读档 | 流程验证通过 | 游戏实测与运行时测试 | 三行对白均位于工具栏上方。一段十二行译文分为四页，语音只播放一次，快速读档回到保存时的页面。 |
| 姉ちゃんのススメ（KaGuYa） | macOS arm64 Debug / Metal | 角色选择、普通及快速存读档、结局与鉴赏 | 流程验证通过 | 游戏实测与自动剧情测试 | 重启后，Aether 存档和原版存档均回到角色选择页。八条结局均返回标题。使用全进度存档验证了 57 段场景回想、80 组 CG 和 18 首音乐。 |
| 少女之剑与秘密的协奏曲（乙女の剣と秘めごとコンチェルト，AdvHD） | Android 14 arm64，小米 14 Pro | 读取第一个手动存档，推进汉化剧情，越过日向的对白 | 流程验证通过 | 安卓真机及原生运行时测试 | 1.2.4 正式版指定游戏编码后成功推进 32 次。同一台手机上，修复后的引擎使用原始游戏文件，从同一存档抵达 45 处不同的对白停顿。 |
| 装甲悪鬼村正（装甲恶鬼村正，N2System） | macOS arm64 Debug / Metal | 第一章中文对白、下跪后的转场、旧存档恢复、快速存读档 | 流程验证通过 | 本地游戏库与原生运行时探针 | 从较早的存档推进，景明下跪后能进入街道和教室。读取原本黑屏的第 2 个存档后，教室背景立即出现，随后可以推进到校长室。 |
| レミニセンス Re:Collect（Majiro） | macOS arm64 Debug，Godot 4.7 / Metal | 中文开场与回想对白、人物名、CG 导入及详情返回 | 流程验证通过 | 本地运行时测试与 Godot 回归探针 | 导入后恢复了 670 条已看图片记录。打开第一张 CG 后右键返回，网格画面逐像素一致。用 Windows 原版 1280×720 截图核对了四句开场和三句回想对白，人物名与正文区域每通道最大误差为 2／255。场景选择页和三张缩放回想 CG 顶部的 1280×500 像素与原版逐像素一致。访问九个鉴赏页，58 次打开详情后右键均返回剧本的网格输入循环。 |
| 残念な俺達の青春事情。（Majiro） | macOS arm64 Debug，Godot 4.7 / Metal | 日版及汉化入口、开场对白、鉴赏进度 | 流程验证通过 | 本地运行时测试与 Godot 回归探针 | CN.exe 和 CN2.exe 均能加载汉化剧本。与 CN.exe 原版导出的 1280×720 首句相比，空字体缓存启动后两行文字的换行、白字和黑边边界一致，最大通道误差为 2／255。另核对了原版缓存的 2,238 个字形，共 1,688,540 个遮罩像素全部一致。测试的 19 次 CG 详情打开后均可右键返回。 |
| オトミミ∞インフィニティー（Majiro） | macOS arm64 Debug，Godot 4.7 / Metal | 标题、开场对白、字体选择及剧本设置页 | 流程验证通过 | 本地运行时测试与 Godot 回归探针 | 已核对写入存档配置的透明度值。随附的部分进度存档恢复了 8 条已看图片记录。 |
| STARLESS（Majiro） | macOS arm64 Debug，Godot 4.7 / Metal | 汉化开场对白、设置页、鉴赏页切换、CG 存档导入 | 流程验证通过 | 本地运行时测试与 Godot 回归探针 | 同一鉴赏画面与 Windows 原版截图对比，RGB 各通道的平均绝对误差为 0.134／255。菜单悬停可读取原版日文音效，第一张 CG 右键返回后的网格画面逐像素一致。访问五个鉴赏页，80 次打开详情后均可右键返回。 核对了汉化包 227 个脚本，正文的 2,935 种编码均与随附字表一致。只导入进度档时，首句的 1,605 个亮色文字像素与原版截图逐点一致。三张汉化设置图均能解码，重启后语音选项保持选中。 |
| レミニセンス（Majiro） | macOS arm64 Debug，Godot 4.7 / Metal | 开场对白、鉴赏详情与返回、与 Windows 原版互读存档 | 流程验证通过 | 本地运行时测试与 Godot 回归探针 | Windows 原版读入 Aether 的存档并再次保存，Aether 读回后停在同一句对白。原版导出的 1280×720 标题逐像素一致。九句对白的正文和角色名对照区域每通道最大误差为 1／255。测试副本删除角色名的两个缓存字形后，角色名区域仍达到同一精度。六页中测试的 72 次 CG 选择，右键均返回剧本的网格输入循环。 |
| ままごと ～ママとないしょのエッチしましょ～（KaGuYa） | macOS arm64，Godot 4.7 / Metal | 片头、对白、普通与快速存读档、设置，两条选择路线抵达结局后返回标题 | 流程验证通过 | 本地运行时测试与 Godot 回归探针 | 用独立的全进度测试档打开了全部 80 组 CG（688 个差分），并将 59 段回想播放至自然返回列表。 |
| しゃぶらレンタル（KaGuYa） | macOS arm64，Godot 4.7 / Metal | 片头、对白、普通与快速存读档、设置，两条选择路线抵达结局后返回标题 | 流程验证通过 | 本地运行时测试与 Godot 回归探针 | 用独立的全进度测试档打开了全部 80 组 CG（1,421 个差分），并将 59 段回想播放至自然返回列表。已读和未读对白的 RGB 设置在重启后保留，画面取色与设置一致。 |
| ママトモ（KaGuYa） | macOS arm64，Godot 4.7 / Metal | 片头、对白、普通与快速存读档、设置，两条选择路线抵达结局后返回标题 | 流程验证通过 | 本地运行时测试与 Godot 回归探针 | 用独立的全进度测试档打开了全部 80 组 CG（587 个差分），并将 58 段回想播放至自然返回列表。22 个原版存档均可恢复。已用 4 张 294 × 166 的原版缩略图核对正文的位置、字重、标点间距和字影，仍有少量像素差异。 |
| ミート・イート・ガール（KaGuYa） | macOS arm64，Godot 4.7 / Metal | 片头、对白、普通与快速存读档、设置，两条选择路线抵达结局后返回标题 | 流程验证通过 | 本地运行时测试与 Godot 回归探针 | 用独立的全进度测试档打开了全部 80 组 CG（1,838 个差分），并将 57 段回想播放至自然返回列表。 |
| 獄淫の尖塔 | macOS arm64 Debug、Android 15 ARM64 模拟器 | 上游标题、剧情推进、游戏目录内的 PC 槽位、跨平台双向读档及 Android 播放器退出 | 流程验证通过 | 原生宿主、游戏库回归探针和 Android 播放器 | Android 读取 macOS 快速档后恢复第一句，macOS 读取 Android 手动档后恢复第二句。 |
| 鏖殺ノ乙女 | macOS arm64 Debug | 1280×720 标题和正文、输入、PCM 音频、重开读档和宿主切换 | 流程验证通过 | 原生宿主和游戏库回归探针 | 两个宿主在同一游戏目录下读写 PC 槽位。 |
| 魔法少女消耗战线 死终Ω神盾（简体版、繁体版） | macOS arm64 Debug | 两个安装目录分别识别、标题和中文正文、音频、输入、重开读档和宿主切换 | 流程验证通过 | 原生宿主和游戏库回归探针 | 两版各自保存于本游戏目录的 sav 文件夹。 |
| 箱庭逻辑（Steam 官方中文） | macOS arm64 Debug 应用 | 中文开局、立绘、存读档、设置、双选项、动画与缩放转场 | 流程验证通过 | JSON 回归探针 | 连读 1,092 句后选择分支并确认旧按钮消失。全 CG 档的 144 格均可打开，21 段回想均可进入并返回。 |
| 夕凪荘のS級の彼女たち | macOS arm64 Debug 应用 | 日文开局、角色特写与立绘、归档语音、存读档、设置、角色路线选择 | 流程验证通过 | JSON 回归探针 | 四个路线按钮选定后消失。用实际剧情解锁首个回想，重启后可查看 CG、播放语音并返回。 |
| 星空TeaPartyえくすとら | macOS arm64 Debug 应用 | 中文补丁、原版片头、立绘、设置、存读档、遮罩动画 | 流程验证通过 | JSON 回归探针 | 全 CG 档的 10 页、114 格首张均与原素材对上，另核对了首组的两个变体。18 段回想均可进入并返回。 |
| ストレイ・シープと死者の声 Vol.1 | macOS arm64 Debug 应用 | 中文补丁、立绘、存读档、设置持久化、CG 与剧情回想 | 流程验证通过 | JSON 回归探针 | 全 CG 档的 80 格均可打开。6 段回想均可进入对白并返回。 |
| 极乐妹土！3（Imouto Paradise! 3） | macOS arm64 Debug 应用 | 中文开局和立绘、动态转场、祭典两项分支、原存档及新存档、设置、动态 CG 和剧情回想 | 流程验证通过 | JSON 回归探针 | 载入全 CG 档后可浏览 92 组 CG 和 75 段剧情回想。 |
| 戦国†恋姫X | macOS arm64 Debug app；Android arm64 本地 Debug APK | 读取已有存档、自定义字体下推进中文对白、小章节列表的分页裁剪与翻页 | 流程验证通过 | [@JasmineLCY](https://github.com/JasmineLCY)、本地测试 | 用户于 2026-11-15 确认。验证覆盖反馈中的第三个存档对白与第四个存档章节选择流程；完整路线及其他平台尚未验证。不包含游戏素材。 |
| 望却のエディシウス（TyranoScript / ASAR） | macOS arm64 Debug app，原生 WKWebView | 标题动画、开始游戏、开场对白推进、复用 KiriKiri/AR 的右侧按钮与拖动、Keyboard / Control Pad、刷新和返回游戏库 | 流程验证通过 | 本地手动 UI | 2026-10-30 验证；移除顶部工具条，游戏占满安全视口；按钮和输入由同一 GameVirtualControls 组件负责，打开和收起菜单不会误推进对白。原始 app.asar 和两个存档文件的 SHA-256 均未改变。存读档、其他平台和完整路线尚未验证；不包含游戏素材。 |
| 向日葵の教会と長い夏休み（Ren'Py 中文移植版） | macOS arm64 Debug app，嵌入式 Ren'Py 8.5.3 / GL2 | 中文标题、游戏请求缩放后鼠标点击开始、24 次推进输入覆盖 10 段中文正文与背景切换、存档缩略图、读档、返回后同进程重新打开并读档、右侧菜单与虚拟按键、连续四次启动 | 流程验证通过 | 本地手动 UI 与 JSON probe | 2026-10-30 验证；兼容长度/偏移倒置的 RPA-3.0 索引及移植版分辨率配置，按原生视口渲染，不实现其定制中间帧缓冲。游戏渲染钩子和导入的 Python 模块按会话重置，贴图清理回调能在重开后重新安装。导入目录 11 个文件的 SHA-256 均未改变。其他平台、视频及完整路线尚未验证；不包含游戏素材。 |
| ROLEPLAYER：小粥姉妹の粘膜ポトレ ぐりぐちゃLIVE！ | macOS arm64 debug app，Godot Native / Metal | 标题、开始游戏、100 次对话点击、开场透明遮罩与模糊效果、角色立绘及表情 | 流程验证通过 | [@JasmineLCY](https://github.com/JasmineLCY)、本地 JSON probe | 2026-10-27 验证；用户已确认立绘渲染正常。存读档、其他平台与完整通关尚未验证。不包含游戏素材。 |
| 兰斯8 / Rance Quest Magnum（中文） | macOS arm64 debug，原生 JSON probe 与 Aether 窗口 | xsystem4 中文标题下的图片索引识别、MonsterInfo 混合编码、TGA 标题/按钮、CJK 字体回退、1024×768 画面、新游戏、20 次点击推进、中文姓名/对白及立绘 | 流程验证通过 | 本地 JSON probe | 2026-10-25 验证；6 项原生单测通过。战斗/3D、存读档、其他平台及完整流程尚未验证；不修改或包含游戏资源。 |
| 兰斯9 赫尔曼革命（中文） | macOS arm64 debug，原生 JSON probe 与 Aether 窗口 | xsystem4 原生启动、补丁版 AFA 索引兼容、1280×720 画面、开场视频、中文标题/菜单、新游戏、中文旁白/对话与立绘、20 次点击推进 | 流程验证通过 | 本地 JSON probe | 2026-10-25 验证；兼容 AFA INFO 长度不含头部的打包格式，不修改游戏资源。3 项原生单测通过；战斗/3D、存读档、其他平台及完整流程尚未验证；不包含游戏资源。 |
| 兰斯4.1 －拯救制药厂－（中文 DAT 版） | macOS arm64 debug，原生 JSON probe 与 Aether 窗口 | system3 原生启动、640×400 渲染、中文菜单/对话、20 次推进、MP3 音乐、读取原目录存档、独立槽位保存并重新打开后读取 | 流程验证通过 | 本地 JSON probe | 2026-10-24 验证；新存档写入独立测试目录，不覆盖导入目录。其他平台与完整流程未验证；不包含游戏资源。 |
| 兰斯4.2 －天使组－（中文 DAT 版） | macOS arm64 debug，原生 JSON probe 与 Aether 窗口 | system3 原生启动、640×400 渲染、中文菜单/对话、背景/人物、20 次推进、MP3 音乐、读取原目录存档、暂停恢复和重新打开 | 流程验证通过 | 本地 JSON probe | 2026-10-24 验证；实际保存流程、其他平台与完整流程未验证；不包含游戏资源。 |
| 兰斯IV －教团的遗产－（中文 ALD 版） | macOS arm64 debug，原生 JSON probe 与 Aether 窗口 | xsystem35 启动、640×480 渲染、进入游戏、中文界面与对话、地图移动、MP3 背景音乐、暂停/恢复和重新打开 | 流程验证通过 | 本地 JSON probe | 2026-10-24 验证，使用独立测试存档。其他平台和存读档流程未验证；不包含游戏资源。 |
| 兰斯5D（中文 ALD 版） | macOS arm64 debug，原生 JSON probe 与 Aether 窗口 | xsystem35 GBK 文字、中文标题与对话、进入游戏、第一章马赛克转场、指针输入、暂停/恢复和重新打开 | 流程验证通过 | 本地 JSON probe | 2026-10-24 验证，使用独立测试存档。其他平台和存读档流程未验证；不包含游戏资源。 |
| 兰斯01 / Rance01（中文） | macOS arm64 debug，原生 JSON probe | xsystem4 GBK 自动识别、1024×768 画面、标题/中文菜单、新游戏、中文对白与点击推进 | 流程验证通过 | 本地 JSON probe | 2026-10-24 验证；使用独立测试存档目录。此次未复测 App 整包及其他平台，不包含游戏资源。 |
| 兰斯02 / Rance02（中文） | macOS arm64 debug，原生 JSON probe | xsystem4 GBK 自动识别、日文 AIN 文件名解析、800×600 画面、标题/中文菜单、新游戏、中文对白与点击推进 | 流程验证通过 | 本地 JSON probe | 2026-10-24 验证；使用独立测试存档目录。此次未复测 App 整包及其他平台，不包含游戏资源。 |
| 战国兰斯 / Sengoku Rance v1.01（中文） | macOS arm64 debug，Aether 主窗口与原生 JSON probe | xsystem4 原生启动、800×600 画面、开场视频/音频、标题、新游戏、中文对白与立绘、点击推进、游戏菜单、暂停恢复与反复重开 | Flow verified | 本地 JSON probe | 2026-10-25 复测：修复短 GBK 标题的自动识别回归；整包中文菜单、开局和 20 次剧情推进通过。 iOS、Android、Linux 的实际游戏流程待验证；不包含游戏资源。 |
| リップリップルズ | Android release APK | 导入、启动、初始标题/UI 与基础输入 | 冒烟验证通过 | [@KYoiRyi](https://github.com/KYoiRyi) | 本地游戏文件不提交到仓库。 |
| Magical Charming! | macOS x64 debug app | 启动时跳过包内缺失的可选开场切入图、标题/菜单渲染、开始游戏按钮分发、首个场景/背景/文字渲染，以及基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 该 iOS 资源包未包含标准 `ab_*` 开场切入图；AetherKiri 只跳过这些缺失开场图对应的等待。本地游戏文件不提交到仓库。 |
| 恋がさくころ桜どき | Linux x64 release app；macOS app；iOS/iPadOS iPad app build | 导入、启动、初始标题/UI 与文本渲染，以及基础输入 | 冒烟验证通过 | [@KYoiRyi](https://github.com/KYoiRyi)、[@MadCcc](https://github.com/MadCcc) | 本地游戏文件不提交到仓库。 |
| ましろ色シンフォニー | Linux x64 release app | 导入、启动、初始标题/UI 与文本渲染，以及基础输入 | 冒烟验证通过 | [@KYoiRyi](https://github.com/KYoiRyi) | 本地游戏文件不提交到仓库。 |
| ましろ色シンフォニー -Love is pure white- Remake for FHD | macOS app；iOS/iPadOS iPad app build | 导入、启动、标题/菜单渲染、场景/文字渲染、音频播放和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| Clover Day's | Linux x64 release app | 导入、启动、初始标题/UI 与文本渲染，以及基础输入 | 冒烟验证通过 | [@KYoiRyi](https://github.com/KYoiRyi) | 本地游戏文件不提交到仓库。 |
| 金色ラブリッチェ -Golden Time- | Linux x64 release app；macOS app；iOS/iPadOS iPad app build | 导入、启动、初始标题/UI 与文本渲染，以及基础输入 | 冒烟验证通过 | [@KYoiRyi](https://github.com/KYoiRyi)、[@MadCcc](https://github.com/MadCcc) | 本地游戏文件不提交到仓库。 |
| もっと！孕ませ！炎のおっぱい異世界 おっぱいバニー学園！ | Web release（Chrome，Vite 本地服务器）；macOS debug 和 release app；iOS/iPadOS iPad app build；Android release APK | 启动、脚本/插件加载、标题/菜单渲染、基础输入、继续/存读档流程、场景鉴赏入口和场景列表渲染、macOS debug 下 MPEG-1/MP2 场景内视频渲染并自然播放完成、CJK/符号字体渲染，以及 Web 端 IndexedDB `/userfs` 持久化行为 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。Web 部署仍需要 COOP/COEP 头。需要 Live2D 的游戏仍需单独提供 Web 版 Live2D Cubism Core 专有运行时。 |
| 【KR】异世界魔法学园 | iOS/iPadOS iPad debug app build | 启动、第一个存档读取、浴室场景/文字渲染、CJK 对话描边对比度和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 游戏原始对白字号为 26px；本地游戏文件不提交到仓库。 |
| もっと！孕ませ！炎のおっぱい異世界 おっぱいスパイ学園！ | macOS debug app；iOS/iPadOS iPad app build | 导入、启动、标题/菜单渲染、复合 BMP/KSD 存档的继续游戏流程，以及基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 喫茶ステラと死神の蝶 | macOS release app；iOS/iPadOS iPad release app build；Android release APK | 启动、标题/菜单渲染、标题背景快速切换/输入压力、继续游戏流程、场景/文字渲染，以及 CJK/符号字体渲染 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| RIDDLE JOKER | macOS release app；iOS/iPadOS iPad release app build；Android release APK | 启动、标题/菜单渲染、标题动画/图层、继续游戏流程、场景/文字渲染、对话输入压力、存读档冒烟，以及 CJK/符号字体渲染 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 9-nine-ここのつここのかここのいろ | macOS release app；iOS/iPadOS iPad release app build；Android release APK | 启动、标题/菜单渲染、画廊/影片播放冒烟、场景/文字渲染，以及 CJK/符号字体渲染 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 9-nine-そらいろそらうたそらのおと | macOS release app；iOS/iPadOS iPad release app build；Android release APK | 启动、标题/菜单渲染、画廊/音乐鉴赏播放冒烟、场景/文字渲染，以及 CJK/符号字体渲染 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| PARQUET | macOS app；iOS/iPadOS iPad app build | 导入、启动、初始标题/UI 与文本渲染，以及基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 9-nine- 新章 | macOS app；iOS/iPadOS iPad app build | 导入、启动、初始标题/UI 与文本渲染，以及基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| as:9-nine- ARTEISIA | macOS app；iOS/iPadOS iPad app build | 导入、启动、初始标题/UI 与文本渲染，以及基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 乱れ雪月華 ～儚く散る細雪～ | macOS debug app；iOS/iPadOS iPad debug app build | 启动、年龄提示与标题/菜单渲染，以及基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 乱れ雪月華 ～月夜の淫舞、狂気の契り～ | macOS debug app；iOS/iPadOS iPad debug app build | 启动、标题/菜单渲染，以及开始游戏过渡前的基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| オトメ*ドメイン | macOS release app；iOS/iPadOS iPad release app build；Android release APK | 启动、标题/菜单渲染、画廊场景回放流程、编译版 PSB 场景标签解析、场景/文字渲染，以及 CJK/符号字体渲染 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| もっと！孕ませ！炎のおっぱい異世界おっぱいメイド学園！ | macOS release app；iOS/iPadOS iPad release app build；Android release APK | 启动、标题/菜单渲染、继续/读档流程、场景/文字渲染、语音播放冒烟、存读档冒烟、退出行为，以及 CJK/符号字体渲染 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| もっと！孕ませ！炎のおっぱい異世界超エロサキュバス学園！ | macOS release app；iOS/iPadOS iPad release app build；Android release APK | 启动、标题/菜单渲染、继续/读档流程、场景/文字渲染、Live2D 渲染冒烟、语音播放冒烟、存读档冒烟，以及 CJK/符号字体渲染 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 天神乱漫 -LUCKY or UNLUCKY!?- | macOS release app；iOS/iPadOS iPad release app build | 启动、开场影片切换、标题/菜单渲染、继续游戏流程、场景/文字渲染、音频播放和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| のーぶる☆わーくす | macOS release app；iOS/iPadOS iPad release app build | 启动、开场影片切换、标题/菜单渲染、继续游戏流程、场景/文字渲染、音频播放和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| サノバウィッチ | macOS release app；iOS/iPadOS iPad release app build | 启动、标题/菜单渲染、继续/读档流程、场景/文字渲染、音频播放和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 千恋＊万花 | macOS release app；iOS/iPadOS iPad release app build | 启动、标题/菜单渲染、继续/读档流程、场景/文字渲染、音频播放和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 天使☆騒々 RE-BOOT! | macOS release app；iOS/iPadOS iPad release app build | 启动、标题/菜单渲染、继续游戏流程、场景/文字渲染、画廊渲染与动画冒烟、音频播放和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| ライムライト・レモネードジャム | Windows x64 debug app；macOS debug 和 release app；iOS/iPadOS iPad release app build | 启动、无闪帧的 Logo 到标题页切换、稳定的标题动画与菜单渲染、继续/读档流程、场景/文字渲染、画廊导航与图像合成、Back Log（历史记录）打开与滚动条拖动时的内存表现、音频播放和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer)、[@KYoiRyi](https://github.com/KYoiRyi)、[@MadCcc](https://github.com/MadCcc)、[@JasmineLCY](https://github.com/JasmineLCY) | 本地游戏文件不提交到仓库。 |

| ワガママハイスペック | macOS release app；iOS/iPadOS iPad release app build | 启动、标题/菜单渲染、继续/读档流程、场景/文字渲染、音乐选择与播放、锁屏恢复音频和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| ワガママハイスペック OC | macOS release app；iOS/iPadOS iPad release app build | 启动、标题/菜单渲染、继续/读档流程、场景/文字渲染、音乐播放、锁屏恢复音频和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 淫母マンション～ママは、性処理肉便器～ | macOS debug 和 release app；iOS/iPadOS iPad release app build | 启动、标题/菜单渲染、场景/文字渲染、音频播放、基础输入，以及开启画面增强后的 4:3 继续/菜单流程、悬停和返回按钮坐标对齐 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 天色＊アイルノーツ | macOS debug app | 启动、标题/菜单渲染、继续/读档流程、背景与角色立绘渲染、SD CG 切换稳定性、场景/文字渲染和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| LOVE³ -ラヴキューブ- | macOS x64 debug app | 启动、标题/菜单渲染、1920×1080 宿主表面下 CanvasWindow 可见坐标输入，以及 GAME START 到初始场景背景的切换 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 使用 KiriKiri 的 OpenGL-era Canvas/Live2D 插件接口；本地游戏文件不提交到仓库。 |
| GINKA | Windows x64 debug app | 导入、启动、标题/菜单渲染、游戏数据加载、背景与角色渲染，以及基础输入 | 冒烟验证通过 | [@KYoiRyi](https://github.com/KYoiRyi) | 本地游戏文件不提交到仓库。 |
| 恋爱、初邂逅 | Linux x64 debug app | 导入、启动、标题/菜单渲染、开始游戏转场、场景与对话渲染、Opus 播放和基础输入 | 冒烟验证通过 | [@KYoiRyi](https://github.com/KYoiRyi) | 原始 native 插件和本地游戏文件不提交到仓库。 |
| NEKOPARA Vol. 1 | macOS debug app | 启动、标题/菜单渲染、Data Load 与首个存档读取流程、场景/文字渲染、E-mote 角色立绘与动画、快速推进对话，以及立绘区域点击事件转发 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| ネコぱら After ラ・ヴレ・ファミーユ | macOS debug app | 启动、标题/菜单渲染、开始游戏流程、场景/文字渲染、E-mote 角色立绘与动画，以及基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| ネコぱらExtra 仔ネコの日の約束 | macOS debug app；iOS/iPadOS iPad debug app build | 导入、启动、标题/菜单渲染、开始游戏流程、场景/文字渲染、无撕裂的 E-mote 角色立绘与动画、420 帧零输入稳定性，以及基础鼠标/触控输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| ネコぱら vol.0 水無月ネコたちの日常！ | macOS debug app | 启动、标题/菜单渲染、开始游戏流程、场景/文字渲染、E-mote 角色立绘与眨眼动画，以及基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| まいてつ -Pure Station- | macOS release app；iOS/iPadOS iPad release app build | 启动、标题/菜单渲染、继续/读档流程、场景/文字渲染、E-mote 角色立绘与动画、鉴赏 CG 导航/合成与图层顺序、音频播放和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| まいてつ Last Run!! | macOS release app；iOS/iPadOS iPad release app build | 启动、标题/菜单渲染、继续/读档流程、场景/文字渲染、E-mote 角色立绘与动画、鉴赏 CG 导航/合成与图层顺序、音频播放、输入压力和 FPS 冒烟 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| フユキス | macOS app；iOS/iPadOS iPad app build | 启动、标题/菜单渲染、第一个存档读取流程、场景/文字渲染、E-mote 角色合成与眨眼、角色距离/姿势原子切换和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| アイカギ2 | macOS app；iOS/iPadOS iPad app build | 导入、启动、初始标题/UI 与文本渲染，以及基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| アイカギ3 | macOS app；iOS/iPadOS iPad app build | 导入、启动、初始标题/UI 与文本渲染，以及基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| アマカノ2 | macOS debug app | 启动、标题/开始/继续游戏流程、姓名输入、场景/文字与 E-mote 角色渲染、音频播放、存档/读档/删除、快进/NEXT/回想日志/设置控件、额外模式导航和基础输入 | 流程验证通过 | [@akitasummer](https://github.com/akitasummer) | 使用 C Runtime（CatSystem2），发布构建中需要有效的咖啡权益；本地游戏文件不提交到仓库。 |
| アマカノ2+ | macOS debug app | 启动、女主角选择、继续/读档流程、场景/文字与角色渲染、音频播放、存读档、快进/NEXT、设置/返回标题、CG/回想/音乐/女主角模式和基础输入 | 流程验证通过 | [@akitasummer](https://github.com/akitasummer) | 使用 C Runtime（CatSystem2），发布构建中需要有效的咖啡权益；本地游戏文件不提交到仓库。 |
| ニュートンと林檎の樹 | macOS debug app | 启动、标题/开始/读档流程、选项、场景/CG/文字与角色头像渲染、音频播放、存读档、NEXT/设置/返回标题控件、额外 CG/回想流程和基础输入 | 流程验证通过 | [@akitasummer](https://github.com/akitasummer) | 使用 C Runtime（CatSystem2），发布构建中需要有效的咖啡权益；本地游戏文件不提交到仓库。 |
| アマカノ3 | macOS debug app；iOS/iPadOS iPad app build（冒烟） | macOS 下启动、继续游戏、第二和第四个存档读取、场景/文字渲染、四角色 E-mote 立绘与动画、口型、表情/脸红渐变、连续对话输入，以及稳定阶段约 50–63 FPS；iPad 导入、启动、初始标题/UI 与基础输入 | 流程验证通过（macOS） | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| D.C.5 ～ダ・カーポ5～ | macOS app；iOS/iPadOS iPad app build | 导入、启动、初始标题/UI 与文本渲染，以及基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| NUKITASHI | macOS app；iOS/iPadOS iPad app build | 导入、启动、标题/菜单渲染、场景/文字渲染、音频播放和基础输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| NUKITASHI2 | macOS app；iOS/iPadOS iPad app build | 导入、冷启动 App、启动动画/标题切换、标题/菜单渲染、场景/文字渲染、音频播放和连续触摸输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 恋騎士 Purely☆Kiss | macOS release app；iOS/iPadOS iPad release app build | 导入、启动、标题/菜单渲染、场景/文字渲染和基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 銃騎士Cutie☆Bullet | macOS release app；iOS/iPadOS iPad release app build | 导入、启动、标题/菜单渲染、场景/文字渲染和基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 聖騎士Melty☆Lovers | macOS release app；iOS/iPadOS iPad release app build | 导入、启动、标题/菜单渲染、场景/文字渲染和基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 将軍様はお年頃 | macOS release app；iOS/iPadOS iPad release app build | 导入、启动、标题/菜单渲染、场景/文字渲染和基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 本地游戏文件不提交到仓库。 |
| 真愛の百合は赤く染まる | Linux x64 release app；iOS/iPadOS iPad release app build | 导入、启动、标题/菜单渲染、开始游戏流程、场景/文字渲染、音频播放和基础输入 | 流程验证通过 | [@KYoiRyi](https://github.com/KYoiRyi) | 本地游戏文件不提交到仓库。 |
| 死に逝く君、館に芽吹く憎悪 | Linux x64 release app；iOS/iPadOS iPad release app build | 导入、启动、标题/菜单渲染、开始游戏流程、场景/文字渲染、音频播放和基础输入 | 流程验证通过 | [@KYoiRyi](https://github.com/KYoiRyi) | 本地游戏文件不提交到仓库。 |
| 枯れない世界と終わる花 | Linux x64 release app；iOS/iPadOS iPad release app build | 导入、启动、标题/菜单渲染、开始游戏流程、场景/文字渲染、音频播放和基础输入 | 流程验证通过 | [@KYoiRyi](https://github.com/KYoiRyi) | 本地游戏文件不提交到仓库。 |
| エッチで一途なド田舎兄さまと、古式ゆかしい病弱妹 | Linux x64 release app；iOS/iPadOS iPad release app build | 导入、启动、标题/菜单渲染、开始游戏流程、场景/文字渲染、音频播放和基础输入 | 流程验证通过 | [@KYoiRyi](https://github.com/KYoiRyi) | 本地游戏文件不提交到仓库。 |
| 大図書館の羊飼い | iOS/iPadOS iPad release app build | ONS 游戏启动与虚拟 Ctrl 按下/松开流程，包括松开后停止快进 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 使用 ONScripterYuri Runtime；本地游戏文件不提交到仓库。 |
| 穢翼のユースティア | macOS debug app；iOS/iPadOS iPad debug app build | ONS 游戏导入、启动、标题/菜单渲染、开始游戏与第二个存档读取流程、开场字幕和转场、场景/文字渲染、音频播放、快进、存档列表滚动，以及鼠标/触控输入 | 流程验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 使用 ONScripterYuri Runtime；本地游戏文件不提交到仓库。 |
| 美少女万華鏡 -呪われし伝説の少女- | macOS debug app；iOS/iPadOS iPad debug app build | ONS 游戏导入、启动、初始标题/菜单渲染、场景/文字渲染、音频播放和基础输入 | 冒烟验证通过 | [@akitaSummer](https://github.com/akitaSummer) | 使用 ONScripterYuri Runtime；本地游戏文件不提交到仓库。 |
| [ディメンション凸ラバース！！](https://crystalia.amusecraft.com/totsulover/) | iOS/iPadOS iPad debug app build 4711、release app build 4714 | Debug 4711：游戏选择、启动和标题渲染。Release 4714：读取已有存档、连续使用菜单 NEXT 跳到选项，以及选项处 NEXT 确认框的显示层级 | 流程验证通过（release 4714） | [@MadCcc](https://github.com/MadCcc) | 使用 SoftPal Runtime。NEXT 验证时已开启跳过未读文本。点击“是”后的确认语音仍缺失；BACK、QUICK SAVE/QUICK LOAD 需单独复测。本地游戏文件不提交到仓库。 |

## KaGuYa 的 macOS 实测

在配有 120 Hz 屏幕的 M1 Pro（16 GB，macOS 14.8.7）上，多引擎 Release 以 60 FPS 为上限播放。四款游戏的 12 组测试和《ママトモ》的三次重新启动共记录 28,660 个连续绘制帧间隔。最慢一帧为 31.956 毫秒（31.29 FPS），出现在《ミート・イート・ガール》的完整特效序列。早期的冷启动测试还出现过约 6 秒的停顿，复测时采到主线程正在等待 macOS 输入法服务。

四款游戏停在标题和已显示完整的对白时，画面都没有重绘。CPU 分别占单个逻辑核心的 3.52%–5.56% 和 6.26%–6.51%。《ママトモ》连续静置 59.92 秒时占用 6.34%，系统热状态为正常。该作的 22 个原版存档都能从读档菜单恢复，各自继续推进 16 条对白，并在首条对白完成一次快速存读档。第 1 页第 4 格的字色和字影以原版 294 × 166 缩略图为参照。

## 如何新增游戏

LucaSystem 的探测分数、启动资源核对和显式脚本运行不计入已验证清单。记录[配对差分](runtime_regression.md#lucasystem)所用的确切版本和实际覆盖范围。正常启动、显示初始界面且输入有效后，才可标记为冒烟验证通过。

每个游戏添加一行，并在同一行记录已验证的平台/构建和验证人的 GitHub handle。不要把
本机游戏路径写进仓库。

只有明确检查过某个流程时，才把结果写成“流程验证通过”。如果运行时、渲染器、文件
系统、视频播放、插件 stub 或字体栈有较大改动，受影响条目应先标记为“需要复测”，
直到重新验证完成。

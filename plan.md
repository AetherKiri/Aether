# AetherLuca 原生运行时

目标是用独立的 C++17 引擎首先运行 Summer Pockets REFLECTION BLUE，再验证 Harmonia、AIR、Kanon 和 LOOPERS。私有包拥有按实例隔离的资源、脚本、场景和播放状态。Aether 通过 Provider v1 C ABI 负责探测、输入和帧呈现。公开构建默认关闭 Luca。

## 任务与验收

- [x] P0a 从 main 新建分支和独立的私有库，版本管理计划与规范。
- [ ] P0b 用 CMake 和可选 vcpkg 工具链构建静态核心、C API 和 Provider。测试创建、失败释放、重开和多实例。验证关闭开关、仅 Luca 无 KRKR2、Native Host 和 Godot 扩展链接。
- [ ] P1a PAK 按名称及 ID 惰性读取、补丁优先级、缓存预算。验证截断、越界、4 GiB 以上位置和重复访问。
- [ ] P1b 识别安装根与 base，校验 PAK 和脚本。联测 N2System 反例、库导入和启动选择。
- [ ] P1c CZ0–4、LZW、调色板、差分、表情合成、字体。逐像素检查原创样本和解压限制。
- [ ] P2 针对各游戏指令表实现字节码、表达式、变量、调用栈、消息、选项和等待。无界面工具验证 60 Hz 轨迹、分支和未知指令位置。
- [ ] P3 RGBA8888 分层混合、移动缩放转场、位图和 FreeType 多语言排版、对话框及输入。宿主内验证真实首帧、对话、选择、暂停恢复、重开和触摸。
- [ ] P4 BGM、语音、音效、WebM/VP9、MVT。验证音量、循环、淡变、同步、跳过和结束回调。
- [ ] P5 菜单、设置、版本化存读档、快速存取、历史、回滚、已读、自动、快进与鉴赏。验证跨会话恢复及损坏存档。
- [ ] P6 在 macOS、Windows、Linux、Android、iOS 分别构建与实机验证。记录冷启动、内存、解码、帧时间和长时间运行结果。

## 进度、问题与提交

勾选表示通过对应验收。未勾选的功能以日志明确列出的子项为限。每批先核实私有提交，再更新 gitlink。主仓提交号在下一批补记。

- 2026-12-12 P0a 从 `432ac63bb7` 创建 `feat/luca-runtime`，GitHub 返回 PRIVATE 和空库。本地发现五个游戏目录。尚无代码、合成测试、平台构建或实机验证。下一步建立核心与宿主契约。
- 私有根提交 `ecc6981`，已核实远端 main 和默认分支。子模块规范见 `packages/AetherLuca/AGENTS.md`。
- PAK 读取器私有提交 `ad9d459`。
- [x] P0a 主仓 `c058b991` 已推送。P0b 探测依赖的 P1a 读取器已支持按名和 ID 限量读取。macOS arm64 AppleClang 21 Release CTest 1/1，通过截断、越界及稀疏文件 4 GiB 测试。只读检查 AIR、Harmonia、Kanon、LOOPERS、RB 的脚本包索引及首条读取，分别为 35、18、42、29、427 项。尚未验证执行。非清单模式缺 Catch2 和 spdlog，改用新 vcpkg 清单目录后全关闭的宿主和扩展构建成功。下一步接入 Provider。

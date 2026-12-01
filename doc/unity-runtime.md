# Aether 的 Unity 运行时

玩家从游戏库导入 Windows Unity 游戏。Aether 识别游戏目录、`*_Data` 或同名启动文件，从 `globalgamemanagers` 或 `data.unity3d` 读取 Unity 版本，随后根据随包清单选择播放器。发行包包含引擎和通用兼容库。场景、菜单、对白、贴图、游戏 DLL 和存档均来自玩家的游戏或存档目录。

## macOS

Unity 2017.4.8f1 和 2018.2.19f1 使用各自版本的官方 Intel Mono Player。Apple Silicon 通过 Rosetta 运行。首次启动时，Aether 在私有缓存中复制散装资源或解开 UnityFS，保留原始目录。缓存标识包含资源信息、SDK、导入器和兼容库的指纹。

- **画面**。导入器读取格式 17 着色器的 D3D11 字节码、关键字和绑定，生成对应版本的 Metal 程序。2017 年的精灵渲染器把每次绘制的颜色传给同一份阶段常量缓冲区。游戏的摄像机、精灵、动画和原版 UI 继续决定最终画面。
- **交互**。Mono 执行导入的游戏程序集。窗口适配层处理桌面窗口的大小、坐标和标题。引擎的桌面光标保持可见、可移出窗口，游戏调用 Windows 的指针重定位接口时也会保留系统指针的位置。
- **插件**。导入器按 Windows 插件导出的接口识别 WebP 和 Opus 解码能力。System.Drawing 使用随播放器提供的原生 GDI+ 和图像编解码库。旧版 Windows Steamworks.NET 调用进入 Aether 的离线后端，在当前游戏的存档库中处理成就、统计、文件读写和完成回调。此路径无需启动 Steam 或登录账号。
- **存档**。播放器将 Unity 的偏好和应用支持目录限定在当前游戏的存档库。使用游戏旁 `SaveData` 的作品也写入该库，导入缓存可以重建。

《逆转裁判123 成步堂精选集》和《苍之彼方的四重奏》的 macOS 验证覆盖原版标题、开始游戏及对白推进。《逆转裁判123》核对了中文标题的背景颜色和第一章对白。《苍之彼方》用原版存档页写入存档，退出播放器后从标题页读回同一句对白。存档内的 480×270 JPEG 保留了当时的场景颜色。

## iPad

发行包内置 Unity 2022.3.62f3 的 arm64 HybridCLR 播放器和导入器。这条路径在设备上解释导入的托管 IL。iPad 的原生插件解析器可以把 Steam 接口绑定到随包的离线服务。

2017.4.8f1 和 2018.2.19f1 的通用 arm64 Framework 来自各自版本的官方 iOS Build Support。两版 SDK 的 Mono 播放器均只有 armv7，arm64 播放器使用 IL2CPP。当前旧版 arm64 播放器缺少执行导入 Mono 程序集以及将其绑定到场景组件的支持，游戏库会在启动前显示该限制。这两款测试游戏在 iPad 上仍不可玩。

## 构建

`packages/AetherUnity/runtime/CMakeLists.txt` 提供导入器和桌面兼容库的构建入口。`tools/stage_aether_unity.py` 接入 macOS 和 iOS 真机的 Debug、Release 导出，校验固定版本的下载摘要并生成清单。默认缓存位于 `out/aether-unity`，也可用 `AETHER_UNITY_BUILD_CACHE` 指定。macOS 构建需要 7-Zip 解开 Unity 的目标平台模块，System.Drawing 的依赖取自签名的 Mono macOS 发行包。[Mono 官方发行包](https://www.mono-project.com/download/stable/)

通过 `git submodule update --init packages/AetherUnity` 初始化私有包。Apple CI 可使用 `AETHER_UNITY_DEPLOY_KEY` 检出。macOS 的 Unity 2022 宿主可用 `AETHER_UNITY_MAC_HOST` 指定，也可以通过 `AETHER_UNITY_EDITOR` 和对应的 macOS IL2CPP 模块构建。分发前运行 `tools/unity_legacy_sdk.py --macos-app` 或 `--ios-ipa` 对最终产物进行校验。

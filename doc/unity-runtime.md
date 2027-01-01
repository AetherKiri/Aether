# Aether 的 Unity 运行时

玩家从游戏库导入 Windows Unity 游戏。Aether 识别游戏目录、`*_Data` 或同名启动文件，从 `globalgamemanagers` 或 `data.unity3d` 读取 Unity 版本，随后根据随包清单选择播放器。发行包包含引擎和通用兼容库。场景、菜单、对白、贴图、游戏 DLL 和存档均来自玩家的游戏或存档目录。

导入时按 Unity 版本和脚本后端选择播放器。新的引擎版本、原生插件接口或着色器特性可能需要补充支持。

## Windows IL2CPP

macOS、iOS 真机和 Android arm64 从 `packages/AetherUnity/runtime/il2cpp/sdk/players.json` 读取 SDK 版本和兼容映射。Android 在打包时还会应用该清单中的 Android 版本映射。三个平台都使用本机 Unity 播放器处理场景、画面、音频和输入。macOS 和 Android 默认对原版 x86 和 x86-64 脚本中的部分热点指令块启用 JIT。其余指令由解释器执行。系统不允许动态生成代码时自动回退到解释器。iOS 构建不包含 JIT。

对比性能时，可设置 `AETHER_UNITY_IL2CPP_BACKEND=interpreter` 关闭 JIT，保留当前平台的解释器优化。设置 `AETHER_UNITY_IL2CPP_FRAME_TIMINGS=1` 可查看执行后端和帧时间。启用 JIT 后，日志还会定期输出采样期间由 JIT 执行的指令数、游戏总指令数和累计编译块数。计算某个场景的覆盖率时，将场景内各次采样的 JIT 指令数之和除以对应的总指令数之和。

导入时选择完整的游戏目录，保留 `GameAssembly.dll`、`*_Data/il2cpp_data/Metadata/global-metadata.dat` 和原版附带的 `baselib.dll` 等文件。脚本嵌在 EXE 内的游戏暂不支持。Unity 2017.4.8f1 只支持 Mono。6000.0.71f1 复用 6000.0.48f1 播放器，导入器核对类布局并在缓存中转换资源。

同一版本在移动端只打包一份播放器。iOS 在载入播放器前选择脚本解释器，Android 在游戏进程启动时选择对应的原生库。版本清单只说明播放器已随包提供，单款游戏还需测试其脚本、资源和插件。

Unity 2020.3.7f1 和 2021.3.35f1 的 IL2CPP 游戏分别使用 2020.3.48f1 和 2021.3.45f1 播放器。导入器核对序列化类型并在缓存中转换资源。请保留游戏自带的 `StreamingAssets`、补丁目录和与 `*_Data` 并列的 `Data` 目录。部分游戏会用 UnityWebRequest 读取这些本地资源，Aether 在引擎内处理这些文件请求，无需给游戏另装兼容补丁。

## macOS

Unity 2017.4.8f1 和 2018.2.19f1 使用各自版本的官方 Intel Mono Player。Apple Silicon 通过 Rosetta 运行。首次启动时，Aether 在私有缓存中复制散装资源或解开 UnityFS，保留原始目录。缓存标识包含资源信息、SDK、导入器和兼容库的指纹。

macOS 播放器在后台运行。Aether 的主窗口按原始宽高比显示 Unity 输出的 Metal 画面，并把鼠标位置换算到游戏坐标。收到首帧后，游戏画面会替换准备面板。按 Command-W 可关闭游戏并返回详情页。

- **画面**。导入器读取格式 17 着色器的 D3D11 字节码、关键字和绑定，生成对应版本的 Metal 程序。2017 年的精灵渲染器把每次绘制的颜色传给同一份阶段常量缓冲区。游戏的摄像机、精灵、动画和原版 UI 继续决定最终画面。
- **交互**。Mono 执行导入的游戏程序集。窗口适配层处理桌面窗口的大小、坐标和标题。引擎的桌面光标保持可见、可移出窗口，游戏调用 Windows 的指针重定位接口时也会保留系统指针的位置。
- **插件**。导入器按 Windows 插件导出的接口识别 WebP 和 Opus 解码能力。System.Drawing 使用随播放器提供的原生 GDI+ 和图像编解码库。旧版 Windows Steamworks.NET 调用进入 Aether 的离线后端，在当前游戏的存档库中处理成就、统计、文件读写和完成回调。此路径无需启动 Steam 或登录账号。
- **存档**。播放器将 Unity 的偏好和应用支持目录限定在当前游戏的存档库。使用游戏旁 `SaveData` 的作品也写入该库，导入缓存可以重建。

《逆转裁判123 成步堂精选集》和《苍之彼方的四重奏》的 macOS 验证覆盖原版标题、开始游戏及对白推进。《逆转裁判123》核对了中文标题的背景颜色和第一章对白。《苍之彼方》用原版存档页写入存档，退出播放器后从标题页读回同一句对白。存档内的 480×270 JPEG 保留了当时的场景颜色。

## Linux

游戏库支持 Unity 2017.4.8f1 和 2018.2.19f1 的 Windows Mono 游戏。首次启动会在每款游戏的缓存中转换 D3D11 着色器和资源包。对应版本的 Linux Player 使用 OpenGL 渲染原版场景，通过 X11 或 XWayland 接收输入。游戏使用的桌面窗口、离线 Steam、WebP、Opus 和 GDI+ 接口由随包运行库提供。每款游戏有单独的存档目录，替换或重建导入缓存可以保留存档。

x86-64 系统原生执行播放器。arm64 系统通过随包的 QEMU 和 x86-64 Linux 用户态库执行同一播放器。《逆转裁判123》的验证覆盖原版菜单、作品选择、第一案对白及音频输出。《苍之彼方的四重奏》的验证覆盖原版标题和开场对白。两款都使用玩家导入的 Windows 游戏数据。

## Android

arm64 设备从游戏库导入完整的 Windows 游戏目录。Unity 2018.2.19f1 使用对应版本的 Android 播放器。2017.4.8f1 的官方 Android 模块仅提供 32 位播放器，Aether 使用支持相同游戏数据布局的 2017.4.16f1 arm64 播放器。

同一主次版本下，Android 为已支持的补丁版本打包一套播放器。例如 2022.3.10f1 和 2022.3.17f1 的 IL2CPP 游戏使用 2022.3.26f1，6000.3.12f1 的 Mono 和 IL2CPP 游戏共用 6000.3.18f1。导入时仍用原始版本校验资源布局。每条版本线只接受清单和导入器已覆盖的来源版本。

首次启动会转换场景、着色器和部分纹理。播放器从系统缓存中挂载转换后的资源。IL2CPP 通过游戏原目录读取外部资源，Mono 的部分资源包和带索引的大文件也会在访问时从原目录读取。请保留原始游戏目录。已转换的资源包会按文件复用，改动游戏主数据时仍可能需要重新准备场景。

Android 设置中的“清除缓存”和 Aether 游戏详情页的清理按钮都可以清除新导入。系统在低存储空间时也可能回收缓存。下次打开时，缺少的资源会重新准备。旧版本在应用数据中留下的导入可从游戏详情页清理，也会在该游戏完成新导入后逐步移除。存档保存在独立的 `savedata/unity` 目录中。

游戏在独立的 Android Activity 中运行，触控事件交给原版 Unity 界面，系统返回键回到 Aether。Mono 加载玩家的游戏 DLL，导入器转换场景、图形程序和资源包。播放器与 Aether 的游戏库进程分开，每款游戏有独立的偏好和存档目录。

IL2CPP 播放器按照导入时记录的游戏宽高比居中显示，窗口较宽时左右留黑边，窗口较高时上下留黑边。游戏画面和触控使用同一块区域。首次导入需要准备资源，在导入缓存有效时再次打开会复用这些资源。

横屏运行时，Android 可能只列出竖屏尺寸。IL2CPP 播放器会保留可用的横屏模式，并补充游戏视图能容纳的常用 16∶9 分辨率。游戏决定菜单中显示哪些档位。已有的画质设置会保留，可在游戏内切换分辨率。

在 Android arm64 模拟器上，《逆转裁判123》可以从原版标题点进第一案，推进到被告候审室的对白，再用系统返回键回到宿主。《苍之彼方的四重奏》已显示原版标题菜单。两版播放器的视频着色器都通过了外部纹理的颜色和透明度读回测试。

## iPhone 和 iPad

发行包内置 Unity 2022.3.62f3 的 arm64 HybridCLR 播放器和导入器。这条路径在设备上解释导入的托管 IL。iPad 的原生插件解析器可以把 Steam 接口绑定到随包的离线服务。

2017.4.8f1 和 2018.2.19f1 各使用对应版本 iOS Build Support 的 arm64 播放器、UnityEngine 模块和内置着色器。构建时从播放器生成模块和脚本绑定注册表。两版播放器通过同一套脚本接口调用 Unity Mono 解释器。解释器从玩家导入的游戏中读取剧情和交互脚本，使用宿主自带的基础类库。安装包里的预编译托管代码只用于基础类库和解释器跳板。

旧版游戏的资源在 Aether 的私有缓存中转换成 Metal 格式。导入器也会扫描子目录里的 UnityFS 包，更新影片资源的目标平台，并转换包内支持的旧版着色器。触控由 Unity 视图接收，桌面插件可以读取当前窗口大小和最近的触点。WebP、Opus、离线 Steam 和用于存档缩略图的 System.Drawing 位图操作使用随包的原生实现。返回 Aether 后可以恢复当前游戏，切换另一款 Unity 游戏需要重新打开 Aether。

iPad Air 模拟器已启动这两版播放器。《苍之彼方》的原版脚本在垃圾回收开启时能打开 12 个资源包，并读出两套角色立绘索引。使用静音测试输出时，Metal 帧中可以看到原版标题菜单，模拟触控点“Game Start”后启动了剧情资源加载。两款游戏的五个外部 UnityFS 影片包均已验证可以转换并重复导入。iPadOS 18.2 模拟器的音频服务阻塞了主线程，两款游戏在 iPad 上连续推进对白、播放声音和读档的流程尚未验证。

## 构建

`packages/AetherUnity/runtime/CMakeLists.txt` 提供导入器和桌面兼容库的构建入口。`tools/stage_aether_unity.py` 接入 macOS 和 iOS 真机的 Debug、Release 导出，校验固定版本的下载摘要并生成清单。默认缓存位于 `out/aether-unity`，也可用 `AETHER_UNITY_BUILD_CACHE` 指定。macOS 构建需要 7-Zip 解开 Unity 的目标平台模块，System.Drawing 的依赖取自签名的 Mono macOS 发行包。[Mono 官方发行包](https://www.mono-project.com/download/stable/)

通过 `git submodule update --init packages/AetherUnity` 初始化私有包。Apple CI 可使用 `AETHER_UNITY_DEPLOY_KEY` 检出。macOS 的 Unity 2022 宿主可用 `AETHER_UNITY_MAC_HOST` 指定，也可以通过 `AETHER_UNITY_EDITOR` 和对应的 macOS IL2CPP 模块构建。首次构建旧版 iOS 解释器需要 autoconf、automake 和 GNU libtool。构建脚本固定 Unity Mono 及其垃圾回收器的源码版本。分发前运行 `tools/unity_legacy_sdk.py --macos-app` 或 `--ios-ipa` 对最终产物进行校验。

Linux 的 Debug 和 Release 导出通过 `tools/stage_unity_linux.py` 校验并打包两版播放器。在 arm64 上构建时需要 Docker 来准备 Debian 的 x86-64 图形、音频依赖和许可证。这些文件随应用分发，玩家可以直接从游戏库启动。

Android 的 Debug 和 Release 导出通过 `tools/stage_unity_android.py` 从校验过的 Unity SDK 提取播放器，使用 NDK 编译 Mono、IL2CPP 脚本解释器、导入器及兼容库。Gradle 将运行时加入 APK。使用 `python3 tools/stage_unity_android.py --verify 应用.apk` 可以检查导出结果中的播放器、版本映射、DEX 与基础类库。

### Unity 下载备用源

构建优先使用已校验的本地缓存，其次访问 Unity 全球 CDN。如果下载失败、跳转到国区或摘要不符，构建会通过 GitHub CLI 尝试读取 `AetherKiri/AetherUnity` 私仓的 `unity-sdk-cache` Release。附件使用官方原始文件名。备用源仅用于 Unity 平台模块，不用于 Mono 等外部依赖；下载的包仍须通过固定摘要校验。

备用源需要安装 `gh`、执行 `gh auth login`，并拥有该私仓的读取权限。官方源和有效本地缓存不需要 GitHub 认证；不要在不可信 PR 作业中配置跨仓库凭据。

# 标签发布（Tagged Releases）

`Release` workflow 的维护者指南。日常构建与各平台启动流程见
[development.zh-CN.md](development.zh-CN.md)。

## 流程

推送形如 `0.3.0` 或 `0.3.0-beta.1` 的 SemVer 标签即可触发 `Release` workflow。
去掉可选前导 `v` 的标签即 Aether 应用内显示的版本号，同时作为 Android
`versionName`。SemVer 数字核心作为 iOS/macOS 营销版本号；GitHub run 号与
attempt 组合出单调递增的 Apple build number 和 Android `versionCode`。

iOS 和 macOS 构建 job 使用 GitHub 托管的 `xcode-27` ARM64 镜像，该镜像目前
处于公开预览阶段。两者均通过
`DEVELOPER_DIR=/Applications/Xcode_27.1.app/Contents/Developer` 固定使用
Xcode 27.1，并在构建前校验版本。[镜像软件清单](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)
列出了该版本携带的 iOS 27.1 和 macOS 27.0 SDK。编译缓存按平台及 Xcode
版本隔离。常规 CI 仍产出未签名 IPA 用于验证。标签发布要求两个 Apple 平台都完成 App Store
签名。将 `AETHERID` 设为已注册的 Bundle ID `com.liuyu.aether.aether`，并配置
以下仓库 Actions secrets：

- `IOS_DISTRIBUTION_CERTIFICATE_BASE64`：base64 编码的 Apple Distribution
  `.p12` 证书与私钥。
- `IOS_DISTRIBUTION_CERTIFICATE_PASSWORD`：该 `.p12` 的密码。
- `IOS_PROVISIONING_PROFILE_BASE64`：base64 编码的 App Store provisioning
  profile，对应 `com.liuyu.aether.aether` 与 team `3JL7FE9XQT`，并启用 App Group
  `group.com.liuyu.aether.aether.game-import`。
- `IOS_GAME_IMPORT_PROVISIONING_PROFILE_BASE64`：base64 编码的 App Store
  profile，对应 `com.liuyu.aether.aether.GameImport`，使用相同 team 与 App Group。
- `MACOS_INSTALLER_CERTIFICATE_BASE64`：base64 编码的 Mac Installer
  Distribution `.p12` 证书与私钥。
- `MACOS_INSTALLER_CERTIFICATE_PASSWORD`：Mac installer `.p12` 的密码。
- `MACOS_PROVISIONING_PROFILE_BASE64`：base64 编码的 Mac App Store
  provisioning profile，对应 `com.liuyu.aether.aether` 与 team `3JL7FE9XQT`。
- `APP_STORE_CONNECT_API_KEY_ID`：App Store Connect API key ID。
- `APP_STORE_CONNECT_API_ISSUER_ID`：App Store Connect issuer ID。
- `APP_STORE_CONNECT_API_PRIVATE_KEY_BASE64`：base64 编码的 App Store
  Connect `AuthKey_*.p8` 文件。

GitHub Release 只发布 Android APK 和 Linux 压缩包。未签名 iOS 包仅在构建机器上验证，不上传。标签构建仍通过 Actions 产物将已签名的 Apple 商店包交给 App Store Connect 上传任务，登录且具有仓库读取权限的用户可以下载这些中转产物。

Android 标签构建需要 `ANDROID_RELEASE_KEYSTORE_BASE64`、`ANDROID_RELEASE_KEYSTORE_ALIAS` 和 `ANDROID_RELEASE_KEYSTORE_PASSWORD`。工作流在两种构建完成后单独签署正式 APK，核对 `apps/godot_app/data/android_release_sha256.txt` 中的证书指纹。轮换证书前应先独立确认新指纹。

常规 CI 发布 Debug APK。若需要跨构建覆盖升级，请将独立 Android 测试 keystore 的 Base64 内容配置为 `ANDROID_DEBUG_KEYSTORE_BASE64`，别名为 `androiddebugkey`，密码为 `android`。上游仓库的受信任 CI 要求此配置存在，并检查 APK 是否匹配指定的 Debug 证书指纹。无法读取密钥的 Fork 和 Dependabot 构建使用临时签名，不能覆盖安装上游测试包。不要复用正式 keystore。

## R2 镜像

GitHub Release 发布后，`publish-r2` job 会把 Android APK 镜像到 Cloudflare R2。
该功能可选：配置缺失时 job 只输出提示，不影响发布。配置以下仓库 variables：

- `R2_ENDPOINT`：S3 端点，例如 `https://<account>.r2.cloudflarestorage.com`。
- `R2_BUCKET`：bucket 名称，默认 `aether`。
- `R2_PUBLIC_BASE_URL`：可选的公开下载基础 URL，用于生成 `latest.json` 中的链接。

以及以下仓库 secrets：

- `R2_ACCESS_KEY_ID`：R2 access key ID。
- `R2_SECRET_ACCESS_KEY`：R2 secret access key。

每次发布都会上传同一份 Android 安装包，分别命名为 `android/<version>/Aether-<version>-android.apk` 和 `android/<version>/AetherKiri-<version>-android.apk`，并写入 `SHA256SUMS.txt`。正式版还会更新 `android/latest/version.txt`、`android/latest/Aether-android-latest.apk` 和旧版固定链接 `android/latest/AetherKiri-android-latest.apk`。工作流会校验每份 APK 的大小和 SHA-256 元数据，最后发布更新清单。

客户端只需请求一次 [latest.json](https://dl.colorcard.cc/latest.json) 即可获取两个渠道的版本信息。正式版沿用原有顶层字段，最新测试版放在可选的 `prerelease` 对象中。两个渠道各自包含更新日志和已上传的 GitHub 安装包链接。发布测试版时保留正式版固定链接，重跑较旧的标签也不会回退任一渠道。带版本号的文件使用一年期不可变缓存，更新清单和正式版固定链接每五分钟重新验证。为这些可变文件配置边缘缓存时，建议使用较短的 TTL。

Android Release 和 Linux 客户端会在上次成功检查满 24 小时后的首次启动时自动检查更新。点击「稍后提醒」后，下次启动时会重新检查。点击「1天内不再提醒」后，客户端会从点击时重新计时 24 小时。手动检查不受间隔限制。开启测试版更新时，客户端按语义化版本号选择两个渠道中较新的版本。清单请求失败、超时或缺少当前渠道或平台的有效信息时，客户端会回退到 GitHub Releases。Android 下载前仍会探测 R2 的版本化 APK，失败时自动回退到 GitHub，并保留独立的 GitHub 备用下载按钮。Linux 安装包仍从 GitHub 下载。macOS 本地构建与 Android Debug 不检查这些更新。

脚本默认保留最新的五个 `android/<version>/` 目录，并额外保护清单中两个渠道指向的版本。可通过仓库变量 `R2_RETAIN_VERSIONS` 调整数量，设为 `0` 可关闭自动清理。

### 补发已发布版本的 Android 镜像

在 `main` 上执行以下命令，将标签替换为 GitHub Release 的完整标签。

```sh
gh workflow run publish-r2.yml --repo AetherKiri/Aether --ref main -f release_tag=1.2.8-alpha.3
```

工作流会根据 GitHub Release 上的摘要校验 APK，只写入对应版本目录下的两个 APK 和
`SHA256SUMS.txt`。补发不会重新构建应用、上传到商店、更新稳定版指针或清理历史版本。

## 商店打包

发布文件夹导入功能前，需要在 Apple Developer 账户注册导入扩展的 App ID 和
共享 App Group，将两个 iOS App ID 都加入该 Group，并重新生成两个 profile。
Xcode 导出工程会自动嵌入操作扩展；手动打包会为主应用和扩展分别指定 profile。
使用其他 Bundle ID 时，扩展 ID 为 `<bundle-id>.GameImport`，Group 为
`group.<bundle-id>.game-import`。

iOS 分享面板应用行的 **Aether** 入口会打开 Aether，将整个文件夹复制到
`Documents/Games`。操作列表中的 **发送到 Aether 视觉小说目录** 先接收到共享
容器，打开 Aether 时自动移入 Games；扩展无法直接访问主应用的 Documents。
两个入口都保留原文件夹及其存档，重名时添加编号，复制未完成的内容不会显示在游戏列表。

macOS App Store 包仅支持 Apple Silicon，启用 App Sandbox，并允许读写用户
选中的文件。Release workflow 会校验签名后的 iOS IPA 与 macOS installer 包，
先上传到 App Store Connect，再发布 GitHub Release。Apple 对已接收的上传做
异步处理；挑选处理完成的构建并提交 App Review 是独立的 App Store Connect
操作。签名或 API 凭据缺失、不完整时，标签发布会直接失败，而不是静默发布
未签名的商店产物。

# Tagged Releases

Maintainer guide for the `Release` workflow. For everyday builds and platform
launch flows see [development.md](development.md).

## Workflow

Pushing a SemVer tag such as `0.3.0` or `0.3.0-beta.1` starts the `Release`
workflow. The tag, without an optional leading `v`, becomes the version shown
inside Aether and the Android `versionName`. The numeric SemVer core becomes
the iOS and macOS marketing version, while the GitHub run number and attempt
produce a monotonically increasing Apple build number and Android
`versionCode`.

The iOS and macOS build jobs use the GitHub-hosted `xcode-27` ARM64 image,
currently in public preview. Both pin Xcode 27.1 through
`DEVELOPER_DIR=/Applications/Xcode_27.1.app/Contents/Developer` and verify the
version before building. The [runner image software list](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)
lists iOS 27.1 and macOS 27.0 SDKs for this Xcode version. Compiler caches are
separated by platform and Xcode version. Regular CI continues to produce an
unsigned IPA for validation. Tagged releases require
App Store signing for both Apple platforms. Set `AETHERID` to the registered
Bundle ID `com.liuyu.aether.aether` and configure these repository Actions
secrets:

- `IOS_DISTRIBUTION_CERTIFICATE_BASE64`: base64-encoded Apple Distribution
  `.p12` certificate and private key.
- `IOS_DISTRIBUTION_CERTIFICATE_PASSWORD`: password for that `.p12`.
- `IOS_PROVISIONING_PROFILE_BASE64`: base64-encoded App Store provisioning
  profile for `com.liuyu.aether.aether` and team `3JL7FE9XQT`, with App Group
  `group.com.liuyu.aether.aether.game-import` enabled.
- `IOS_GAME_IMPORT_PROVISIONING_PROFILE_BASE64`: base64-encoded App Store
  profile for `com.liuyu.aether.aether.GameImport`, with the same team and App Group.
- `MACOS_INSTALLER_CERTIFICATE_BASE64`: base64-encoded Mac Installer
  Distribution `.p12` certificate and private key.
- `MACOS_INSTALLER_CERTIFICATE_PASSWORD`: password for the Mac installer
  `.p12`.
- `MACOS_PROVISIONING_PROFILE_BASE64`: base64-encoded Mac App Store
  provisioning profile for `com.liuyu.aether.aether` and team `3JL7FE9XQT`.
- `APP_STORE_CONNECT_API_KEY_ID`: App Store Connect API key ID.
- `APP_STORE_CONNECT_API_ISSUER_ID`: App Store Connect issuer ID.
- `APP_STORE_CONNECT_API_PRIVATE_KEY_BASE64`: base64-encoded App Store
  Connect `AuthKey_*.p8` file.

GitHub Releases publish only the Android APK and Linux archive. Unsigned iOS packages are checked on the build runner and are not uploaded. Tagged workflows still transfer signed Apple packages to the App Store Connect upload jobs through Actions artifacts, which are readable by signed-in users with repository read access.

Android tag builds require `ANDROID_RELEASE_KEYSTORE_BASE64`, `ANDROID_RELEASE_KEYSTORE_ALIAS` and `ANDROID_RELEASE_KEYSTORE_PASSWORD`. The workflow signs the APK after both builds finish. It compares the release certificate with `apps/godot_app/data/android_release_sha256.txt`. Verify certificate changes independently before updating this file.

Regular CI publishes the Debug APK. To keep the test signature stable across runs, set `ANDROID_DEBUG_KEYSTORE_BASE64` to a separate base64-encoded Android debug keystore with alias `androiddebugkey` and password `android`. Trusted CI in the upstream repository requires this secret and checks the APK against the pinned Debug fingerprint. Fork and Dependabot builds without access use a temporary key and cannot upgrade the upstream Debug installation. Never reuse the release keystore.

## R2 Mirror

The `publish-r2` job runs after the GitHub Release is published and mirrors the
Android APK to Cloudflare R2. It is optional; when configuration is missing the
job logs a notice and leaves the release untouched. Configure these repository
variables:

- `R2_ENDPOINT`: S3 endpoint, e.g. `https://<account>.r2.cloudflarestorage.com`.
- `R2_BUCKET`: bucket name; defaults to `aether`.
- `R2_PUBLIC_BASE_URL`: optional public download base URL used in `latest.json`.

And these repository secrets:

- `R2_ACCESS_KEY_ID`: R2 access key ID.
- `R2_SECRET_ACCESS_KEY`: R2 secret access key.

Each release publishes the Android APK as both `android/<version>/Aether-<version>-android.apk` and `android/<version>/AetherKiri-<version>-android.apk` alongside `SHA256SUMS.txt`. Stable releases also update `android/latest/version.txt`, `android/latest/Aether-android-latest.apk` and the legacy `android/latest/AetherKiri-android-latest.apk`. The job verifies the size and SHA-256 metadata of each APK before publishing the manifest.

The app checks [latest.json](https://dl.colorcard.cc/latest.json) once for both channels. Stable fields stay at the root for compatibility. The optional `prerelease` object holds the latest preview. Each channel includes its own release notes and links to uploaded GitHub assets. Publishing a preview leaves the stable links intact. Replaying an older tag cannot roll back either channel. Versioned files use a one-year immutable cache. The manifest and stable aliases revalidate after five minutes. Keep any edge cache rules for these mutable files short.

Android Release and Linux check on the first launch at least 24 hours after the last successful check. “Remind Me Later” allows a new check on the next launch. “Don’t Remind Me for 1 Day” starts a fresh 24-hour interval. Manual checks bypass the interval. Users who opt into previews get the higher semantic version across the two channels. The app falls back to GitHub Releases if the manifest request fails, times out or lacks usable data for the requested channel or platform. Android still probes the versioned R2 APK before opening it, falls back to GitHub on failure and offers a separate GitHub download button. Linux packages remain on GitHub. Local macOS builds and Android Debug skip these checks.

The script keeps the five newest `android/<version>/` directories and protects both versions referenced by the manifest, even if they fall outside that limit. Set the repository variable `R2_RETAIN_VERSIONS` to change the count or use `0` to disable pruning.

### Repair a published Android mirror

To repair an existing release, run the mirror workflow on `main` with the exact tag.

```sh
gh workflow run publish-r2.yml --repo AetherKiri/Aether --ref main -f release_tag=1.2.8-alpha.3
```

The workflow checks the APK against the digest on the published GitHub Release,
then writes both APK names and `SHA256SUMS.txt` under that version only.
It skips builds, store uploads, stable pointer updates, and retention cleanup.

## Store Packaging

Register the game-import extension App ID and the shared App Group in the Apple
Developer account, assign the group to both iOS App IDs, and regenerate both
profiles before releasing this feature. Xcode exports embed the Action extension
automatically; manual packaging signs each target with its own profile. With a
different app bundle ID, the extension is `<bundle-id>.GameImport` and the group
is `group.<bundle-id>.game-import`.

The iOS share sheet's **Aether** app entry opens Aether and copies the selected
folder into `Documents/Games`. **Send to Aether Visual Novels** receives the
folder in the shared container; opening Aether completes the move into Games.
The extension cannot directly access the application's Documents directory.
Both paths preserve the source folder and its save files. Existing names receive
a numbered suffix; partial imports remain hidden until the copy finishes.

The macOS App Store package is Apple Silicon-only, enables App Sandbox, and
allows read-write access to files selected by the user. The Release workflow
validates and uploads the signed iOS IPA and macOS installer package to App
Store Connect before publishing the GitHub Release. Apple processes accepted
uploads asynchronously; selecting the processed builds and submitting them to
App Review remains a separate App Store Connect operation. Missing or partial
signing and API credentials fail the tagged release instead of silently
publishing an unsigned store artifact.

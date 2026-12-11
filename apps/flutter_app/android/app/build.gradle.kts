plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

dependencies {
    testImplementation("junit:junit:4.13.2")
}

val flutterPlatform = providers.gradleProperty("target-platform").orNull
val defaultAetherAbi = if (flutterPlatform == "android-x64") "x86_64" else "arm64-v8a"
val aetherAbi = providers.gradleProperty("aetherAndroidAbi").orElse(defaultAetherAbi).get()
require(aetherAbi in setOf("arm64-v8a", "x86_64")) { "Unsupported Aether Android ABI: $aetherAbi" }
val aetherStage = rootProject.layout.projectDirectory.dir("../build/aether_android/$aetherAbi")
val tyranoSources = rootProject.layout.projectDirectory.dir("../../../bridge/tyrano_runtime/android/src/main/java")

android {
    namespace = "org.github.krkr2.aether.flutter.preview"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }
    sourceSets.getByName("main").java.srcDir(tyranoSources)

    defaultConfig {
        applicationId = "org.github.krkr2.aether.flutter.preview"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk.abiFilters += aetherAbi
    }

    for (mode in listOf("debug", "profile", "release")) {
        sourceSets.maybeCreate(mode).apply {
            if (mode == "release") {
                val nativeNetworkNotices = listOf("softpal/AetherSoftPal.txt", "artemis/Lua.txt")
                if (nativeNetworkNotices.any { aetherStage.file("$mode/assets/licenses/$it").asFile.isFile }) {
                    manifest.srcFile("src/nativeNetwork/AndroidManifest.xml")
                }
            }
            jniLibs.srcDir(aetherStage.dir("$mode/jni"))
            assets.srcDir(aetherStage.dir("$mode/assets"))
            val renpy = aetherStage.dir("$mode/renpy")
            java.srcDir(renpy.dir("java"))
            jniLibs.srcDir(renpy.dir("jni"))
            assets.srcDir(renpy.dir("assets"))
        }
    }

    buildTypes.configureEach { proguardFiles(file("renpy-rules.pro")) }
}

androidComponents.onVariants { variant ->
    val renpy = aetherStage.dir("${variant.buildType}/renpy")
    variant.manifestPlaceholders.put("aetherRenpyEnabled", renpy.file(".complete").asFile.isFile.toString())
}

for (mode in listOf("debug", "profile", "release")) {
    val variant = mode.replaceFirstChar { it.uppercaseChar() }
    val verifyNativeStage = tasks.register("verify${variant}AetherNativeStage") {
        doLast {
            val stage = aetherStage.dir(mode)
            val libraries = listOf("libaether_flutter_android.so", "libaether_native_host.so", "libengine_api.so", "libc++_shared.so")
            val missing = libraries.filterNot { stage.file("jni/$aetherAbi/$it").asFile.isFile }
            val assets = listOf("aetherkiri-runtime-cjk.otf", "font-fallbacks/aetherkiri-runtime-symbols.ttf",
                "font-fallbacks/NotoSansSymbols2-OFL.txt", "aether_tyrano_host.js")
            check(missing.isEmpty() && assets.all { stage.file("assets/$it").asFile.isFile }) {
                "Stage the Aether native host and assets for $mode/$aetherAbi with build_android.sh --$mode --native-only."
            }
        }
    }
    tasks.matching { it.name == "pre${variant}Build" }.configureEach { dependsOn(verifyNativeStage) }
}

flutter {
    source = "../.."
}

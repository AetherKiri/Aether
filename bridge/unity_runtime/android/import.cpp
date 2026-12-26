#include "../legacy_settings.h"
#include "../packed_data.h"
#include "../legacy_plugin_exports.h"
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <filesystem>
#include <jni.h>
#include <string>

extern "C" int EmuImportLegacyAndroidWithTextures(const char *, char *, size_t, bool);
extern "C" int EmuPrepareVersionResource(const char *, const char *, char *, size_t);
namespace {
std::string Text(JNIEnv *env, jstring value) {
    if (!value) return {};
    const auto length = env->GetStringLength(value);
    std::u16string utf16(static_cast<size_t>(length), u'\0');
    if (length) env->GetStringRegion(value, 0, length, reinterpret_cast<jchar *>(utf16.data()));
    return std::filesystem::path(utf16).string();
}
}
extern "C" JNIEXPORT jstring JNICALL Java_org_aether_unity_GameImport_unpack(
        JNIEnv *env, jclass, jstring archive, jstring destination) {
    try {
        aether::unity::UnpackPlayerData(Text(env, archive), Text(env, destination));
        return nullptr;
    } catch (const std::exception &error) { return env->NewStringUTF(error.what()); }
}
extern "C" JNIEXPORT jstring JNICALL Java_org_aether_unity_GameImport_convert(
        JNIEnv *env, jclass, jstring directory, jstring version, jboolean astc) {
    try {
        auto path = Text(env, directory);
        auto revision = Text(env, version);
        if (revision == "2017.4.8f1" || revision == "2018.2.19f1") {
            aether::unity::SelectLegacyRenderer(std::filesystem::path(path) / "globalgamemanagers",
                    revision, aether::unity::LegacyRenderer::OpenGLES3);
        }
        char error[768]{};
        if (EmuImportLegacyAndroidWithTextures(path.c_str(), error, sizeof(error), astc == JNI_TRUE))
            return env->NewStringUTF(error);
        return nullptr;
    } catch (const std::exception &error) { return env->NewStringUTF(error.what()); }
}

extern "C" JNIEXPORT jstring JNICALL Java_org_aether_unity_GameImport_versionResource(
        JNIEnv *env, jclass, jstring source, jstring destination) {
    try {
        auto src = Text(env, source);
        auto dst = Text(env, destination);
        char error[768]{};
        if (EmuPrepareVersionResource(src.c_str(), dst.c_str(), error, sizeof(error)))
            return env->NewStringUTF(error[0] ? error : "Could not prepare the game version resource.");
        return nullptr;
    } catch (const std::exception &error) { return env->NewStringUTF(error.what()); }
}

extern "C" JNIEXPORT jboolean JNICALL Java_org_aether_unity_GameImport_media(JNIEnv *env, jclass, jstring filename) {
    const int file = open(Text(env, filename).c_str(), O_RDONLY | O_CLOEXEC);
    if (file < 0) return JNI_FALSE;
    struct stat info{};
    void *bytes = MAP_FAILED;
    if (fstat(file, &info) == 0 && S_ISREG(info.st_mode) && info.st_size > 0)
        bytes = mmap(nullptr, info.st_size, PROT_READ, MAP_PRIVATE, file, 0);
    close(file);
    if (bytes == MAP_FAILED) return JNI_FALSE;
    bool supported = aether::unity::HasMediaAdapterABI({static_cast<const char *>(bytes), size_t(info.st_size)});
    munmap(bytes, info.st_size);
    return supported ? JNI_TRUE : JNI_FALSE;
}

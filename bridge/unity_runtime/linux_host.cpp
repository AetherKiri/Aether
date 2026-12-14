// Import a desktop Mono game into its private cache, then replace this helper
// with the selected player.
#include "legacy_plugin_exports.h"
#include "legacy_settings.h"
#include "packed_data.h"
#include <pugixml.hpp>
#include <algorithm>
#include <cctype>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string_view>
#include <system_error>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <linux/fs.h>
#include <sys/prctl.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>
#include <vector>

namespace fs = std::filesystem;
namespace {
    std::string Read(const fs::path &file) {
        std::ifstream stream(file, std::ios::binary);
        if(!stream)
            throw std::runtime_error("Cannot open " + file.string());
        return { std::istreambuf_iterator<char>(stream), {} };
    }
    void Write(const fs::path &file, const std::string &value) {
        auto tmp = file.string() + ".tmp";
        std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
        out << value;
        out.close();
        if(!out)
            throw std::runtime_error("Cannot write " + file.string());
        fs::rename(tmp, file);
    }
    void CopyGameFile(const fs::path &from, const fs::path &to) {
        // Reflink immutable input into the writable import on supporting
        // filesystems.
        int src = open(from.c_str(), O_RDONLY | O_CLOEXEC);
        if(src < 0)
            throw std::system_error(errno, std::generic_category(),
                                    from.string());
        int dst =
            open(to.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
        if(dst < 0) {
            int err = errno;
            close(src);
            throw std::system_error(err, std::generic_category(), to.string());
        }
        bool cloned = ioctl(dst, FICLONE, src) == 0;
        close(src);
        close(dst);
        if(!cloned)
            fs::copy_file(from, to, fs::copy_options::overwrite_existing);
    }
    std::string Lower(std::string n) {
        std::transform(n.begin(), n.end(), n.begin(),
                       [](unsigned char c) { return std::tolower(c); });
        return n;
    }
    std::vector<fs::path> DesktopSidecars(const fs::path &data) {
        auto parent = data.parent_path();
        auto archive = parent / "CatSystem";
        if(!fs::is_regular_file(data / "Managed/CatSystem.File.dll") ||
           !fs::is_directory(archive))
            return {};
        std::vector<fs::path> paths{ archive };
        auto name = data.filename().string();
        if(name.size() > 5 && Lower(name.substr(name.size() - 5)) == "_data") {
            auto exe = Lower(name.substr(0, name.size() - 5) + ".exe");
            for(const auto &entry : fs::directory_iterator(parent)) {
                if(entry.is_regular_file() &&
                   Lower(entry.path().filename().string()) == exe) {
                    paths.push_back(entry.path());
                    break;
                }
            }
        }
        return paths;
    }
    std::string Snapshot(const fs::path &data, const fs::path &pack,
                         const std::vector<fs::path> &sidecars) {
        std::set<std::string> entries;
        auto record = [&](const fs::path &base, const fs::path &path) {
            std::ostringstream row;
            row << std::quoted(path.lexically_relative(base).string())
                << ' ' << fs::file_size(path) << ' '
                << fs::last_write_time(path).time_since_epoch().count() << '\n';
            entries.insert(row.str());
        };
        for(const auto &f : fs::recursive_directory_iterator(data)) {
            if(f.is_symlink())
                throw std::runtime_error(
                    "Unity data contains a symbolic link: " +
                    f.path().string());
            if(!f.is_regular_file())
                continue;
            record(data, f.path());
        }
        for(const auto &sidecar : sidecars) {
            auto base = sidecar.parent_path();
            if(fs::is_symlink(sidecar))
                throw std::runtime_error(
                    "Unity sidecar contains a symbolic link: " +
                    sidecar.string());
            if(fs::is_regular_file(sidecar)) {
                record(base, sidecar);
                continue;
            }
            for(const auto &f : fs::recursive_directory_iterator(sidecar)) {
                if(f.is_symlink())
                    throw std::runtime_error(
                        "Unity sidecar contains a symbolic link: " +
                        f.path().string());
                if(f.is_regular_file())
                    record(base, f.path());
            }
        }
        std::ostringstream all;
        all << std::quoted(data.string()) << '\n'
            << Read(pack / "pack-id") << '\n';
        for(auto &v : entries)
            all << v;
        return all.str();
    }
    void ImportData(const fs::path &source, const fs::path &data,
                    const fs::path &kit) {
        if(!fs::exists(source / "globalgamemanagers"))
            aether::unity::UnpackPlayerData(source / "data.unity3d", data);
        else
            fs::create_directories(data);
        for(auto it = fs::recursive_directory_iterator(source);
            it != fs::recursive_directory_iterator(); ++it) {
            auto rel = it->path().lexically_relative(source);
            auto top = *rel.begin();
            if(top == "data.unity3d" || top == "Mono" ||
               top == "MonoBleedingEdge") {
                if(it->is_directory())
                    it.disable_recursion_pending();
                continue;
            }
            if(it->is_symlink())
                throw std::runtime_error(
                    "Unexpected symbolic link in Unity import");
            auto dst = data / rel;
            if(it->is_directory())
                fs::create_directories(dst);
            else if(it->is_regular_file() && !fs::exists(dst))
                CopyGameFile(it->path(), dst);
            else if(fs::is_directory(dst))
                throw std::runtime_error("Conflicting UnityFS member " +
                                         rel.string());
        }
        const auto font = data / "Managed/UnityEngine.TextCoreFontEngineModule.dll";
        if(kit.filename() == "2021.3.45f1" && fs::is_regular_file(font))
            fs::rename(font, data.parent_path() / "textcore-source");
        fs::copy(kit / "Data", data,
                 fs::copy_options::recursive |
                     fs::copy_options::overwrite_existing);
    }
    bool SteamName(std::string name) {
        name = Lower(name);
        if(name.rfind("i:", 0) == 0)
            name.erase(0, 2);
        return name == "steam_api" || name == "steam_api.dll" ||
            name == "steam_api64" || name == "steam_api64.dll" ||
            name == "libsteam_api.so";
    }
    void ConfigureMono(const fs::path &data) {
        std::set<std::string> modules{ "steam_api", "steam_api.dll",
                                       "steam_api64", "steam_api64.dll",
                                       "libsteam_api.so" };
        const auto plugins = data / "Plugins";
        if(fs::is_directory(plugins))
            for(const auto &f : fs::recursive_directory_iterator(plugins)) {
                if(f.is_regular_file() &&
                   Lower(f.path().extension()) == ".dll" &&
                   aether::unity::HasMediaAdapterABI(Read(f.path()))) {
                    modules.insert(f.path().filename());
                    modules.insert(f.path().stem());
                }
            }
        auto config = [&](const fs::path &path, bool global) {
            pugi::xml_document document;
            if(!document.load_file(path.c_str()))
                throw std::runtime_error("Unreadable Mono configuration: " +
                                         path.string());
            auto root = document.child("configuration");
            if(!root)
                throw std::runtime_error("Invalid Mono configuration: " +
                                         path.string());
            bool replace = global;
            for(auto m = root.first_child(); m;) {
                auto next = m.next_sibling();
                if(std::string_view(m.name()) == "dllmap" &&
                   SteamName(m.attribute("dll").value())) {
                    root.remove_child(m);
                    replace = true;
                }
                m = next;
            }
            if(!replace)
                return;
            for(auto &name : modules) {
                if(!global && !SteamName(name))
                    continue;
                auto m = root.append_child("dllmap");
                m.append_attribute("dll") = ("i:" + name).c_str();
                m.append_attribute("target") = "libAetherUnityCompatibility.so";
            }
            if(!document.save_file(path.c_str(), "",
                                   pugi::format_no_declaration))
                throw std::runtime_error("Could not write Mono configuration");
        };
        for(auto name : { "Mono", "MonoBleedingEdge" }) {
            auto path = data / name / "etc/mono/config";
            if(fs::exists(path))
                config(path, true);
        }
        for(const auto &f : fs::directory_iterator(data / "Managed"))
            if(f.is_regular_file() && Lower(f.path().extension()) == ".config")
                config(f.path(), false);
    }
    void RunImporter(const fs::path &tool, const char *mode,
                     const fs::path &arg1, const char *arg2) {
        const auto parent = getpid();
        auto pid = fork();
        if(pid < 0)
            throw std::system_error(errno, std::generic_category(),
                                    "Starting the Unity importer");
        if(!pid) {
            if(prctl(PR_SET_PDEATHSIG, SIGTERM) != 0 || getppid() != parent)
                _exit(1);
            execl(tool.c_str(), tool.c_str(), mode, arg1.c_str(), arg2, nullptr);
            _exit(127);
        }
        int status;
        while(waitpid(pid, &status, 0) < 0)
            if(errno != EINTR)
                throw std::system_error(errno, std::generic_category());
        if(!WIFEXITED(status) || WEXITSTATUS(status) != 0)
            throw std::runtime_error("Failed to convert Unity game resources.");
    }
    void Convert(const fs::path &tool, const fs::path &data) {
        RunImporter(tool, "legacy-gl-data", data, "linux");
    }
    void StageSidecars(const fs::path &tool, const fs::path &stage,
                       const std::vector<fs::path> &sidecars) {
        for(const auto &sidecar : sidecars) {
            auto dest = stage / sidecar.filename();
            if(Lower(sidecar.extension().string()) == ".exe") {
                RunImporter(tool, "version-resource", sidecar, dest.c_str());
                continue;
            }
            fs::create_directories(dest);
            for(const auto &entry : fs::recursive_directory_iterator(sidecar)) {
                if(entry.is_symlink())
                    throw std::runtime_error(
                        "Unexpected symbolic link in Unity sidecar");
                auto target = dest / entry.path().lexically_relative(sidecar);
                if(entry.is_directory())
                    fs::create_directories(target);
                else if(entry.is_regular_file())
                    CopyGameFile(entry.path(), target);
            }
        }
    }
    void PrepareCatSystemConfig(const fs::path &config, const fs::path &data) {
        auto destination = config;
        auto info = data / "app.info";
        if(fs::is_regular_file(info)) {
            auto text = Read(info);
            std::string_view view(text);
            auto nl = view.find('\n');
            if(nl != std::string_view::npos) {
                auto second = view.substr(nl + 1);
                auto nl2 = second.find('\n');
                if(nl2 != std::string_view::npos)
                    second = second.substr(0, nl2);
                std::string_view parts[2] = { view.substr(0, nl), second };
                for(auto part : parts) {
                    while(!part.empty() && part.back() == '\r')
                        part.remove_suffix(1);
                    bool bad = part.empty() || part == "." || part == "..";
                    for(unsigned char c : part)
                        if(c < 0x20 || c == 0x7f || c == '/' || c == '\\' || c == ':')
                            bad = true;
                    if(bad) {
                        destination = config;
                        break;
                    }
                    destination /= part;
                }
            }
        }
        fs::create_directories(destination);
    }
    void SeedSaves(const fs::path &src, const fs::path &bank) {
        auto store = bank / "SaveData";
        if(fs::is_directory(store))
            return;
        auto tmp = bank / (".unity-saves-" + std::to_string(getpid()));
        fs::create_directory(tmp);
        try {
            if(fs::is_directory(src)) {
                for(const auto &entry : fs::recursive_directory_iterator(src)) {
                    const auto dst = tmp / entry.path().lexically_relative(src);
                    if(entry.is_symlink())
                        continue;
                    if(entry.is_directory())
                        fs::create_directories(dst);
                    else if(entry.is_regular_file())
                        fs::copy_file(entry.path(), dst);
                }
            }
            std::error_code error;
            fs::rename(tmp, store, error);
            if(error && !fs::is_directory(store))
                throw std::system_error(error);
            fs::remove_all(tmp);
        } catch(...) {
            fs::remove_all(tmp);
            throw;
        }
    }
} // namespace
int main(int argc, char **argv) {
    if(argc != 6)
        return 2;
    const fs::path state = fs::absolute(argv[5]);
    try {
        const fs::path root = fs::canonical("/proc/self/exe").parent_path();
        const fs::path source = fs::canonical(argv[1]),
                       cache = fs::weakly_canonical(fs::absolute(argv[3])),
                       bank = fs::weakly_canonical(fs::absolute(argv[4]));
        for(const auto &path : { cache, bank }) {
            const auto relative = path.lexically_relative(source);
            if(!relative.empty() && *relative.begin() != "..")
                throw std::runtime_error("The Unity cache and save bank must "
                                         "be outside the imported data.");
        }
        std::string version = argv[2];
        if(version.empty() || version.find('/') != std::string::npos ||
           version.find('\\') != std::string::npos ||
           version.find("..") != std::string::npos)
            throw std::runtime_error("Unsupported Unity player version");
        auto kit = root / version;
        if(!fs::is_regular_file(kit / "pack-id") ||
           !fs::is_regular_file(kit / "LinuxPlayer"))
            throw std::runtime_error("Unsupported Unity player version");
        fs::create_directories(cache);
        fs::create_directories(bank);
        auto fd = open((cache / "player.lock").c_str(), O_RDWR | O_CREAT, 0600);
        if(fd < 0 || flock(fd, LOCK_EX | LOCK_NB) != 0)
            throw std::runtime_error("This Unity import is already in use.");
        auto active = cache / "Player", stage = cache / "preparing",
             old = cache / "previous";
        const auto sidecars = DesktopSidecars(source);
        const auto snapshot = Snapshot(source, kit, sidecars);
        if(!fs::is_regular_file(active / "source-index") ||
           Read(active / "source-index") != snapshot) {
            fs::remove_all(stage);
            fs::create_directory(stage);
            auto data = stage / "Player_Data";
            ImportData(source, data, kit);
            if(version == "2017.4.8f1" || version == "2018.2.19f1") {
                aether::unity::SelectLegacyRenderer(
                    data / "globalgamemanagers", version,
                    aether::unity::LegacyRenderer::OpenGLCore);
            }
            ConfigureMono(data);
            StageSidecars(root / "emuimport", stage, sidecars);
            Convert(root / "emuimport", data);
            fs::copy_file(kit / "LinuxPlayer", stage / "Player");
            if(fs::is_regular_file(kit / "UnityPlayer.so"))
                fs::copy_file(kit / "UnityPlayer.so", stage / "UnityPlayer.so");
            Write(stage / "source-index", snapshot);
            fs::remove_all(old);
            if(fs::exists(active))
                fs::rename(active, old);
            fs::rename(stage, active);
        }
        fs::remove_all(old);
        SeedSaves(source.parent_path() / "SaveData", bank);
        auto mount = active / "SaveData", tmp = active / ".saves-link";
        fs::remove(tmp);
        fs::create_directory_symlink(bank / "SaveData", tmp);
        fs::rename(tmp, mount);
        fs::create_directories(bank / "home");
        fs::create_directories(bank / "config");
        if(fs::is_directory(active / "CatSystem"))
            PrepareCatSystemConfig(bank / "config", active / "Player_Data");
        if(const auto *home = std::getenv("HOME")) {
            auto authority = fs::path(home) / ".Xauthority";
            if(fs::is_regular_file(authority))
                setenv("XAUTHORITY", authority.c_str(), 0);
            const auto *config = std::getenv("XDG_CONFIG_HOME");
            auto pulse =
                (config ? fs::path(config) : fs::path(home) / ".config") /
                "pulse/cookie";
            if(fs::is_regular_file(pulse))
                setenv("PULSE_COOKIE", pulse.c_str(), 0);
        }
        setenv("HOME", (bank / "home").c_str(), 1);
        setenv("XDG_CONFIG_HOME", (bank / "config").c_str(), 1);
        setenv("XDG_DATA_HOME", (bank / "data").c_str(), 1);
        setenv("USERPROFILE", (bank / "home").c_str(), 1);
        setenv("APPDATA", (bank / "AppData/Roaming").c_str(), 1);
        setenv("LOCALAPPDATA", (bank / "AppData/Local").c_str(), 1);
        setenv("AETHER_UNITY_SAVE_ROOT", bank.c_str(), 1);
        fs::current_path(active);
        auto log = (cache / "Player.log").string();
        std::vector<std::string> args;
        const auto guest = root / "x86_64";
        const auto mono = active.string() + ":" +
            (active / "Player_Data/Mono/x86_64").string() + ":" +
            (active / "Player_Data/MonoBleedingEdge/x86_64").string();
        if(fs::exists(guest / "qemu-x86_64")) {
            auto sysroot = guest / "sysroot";
            auto lib = (sysroot / "usr/lib/x86_64-linux-gnu").string();
            args = { (guest / "qemu-x86_64").string(),
                     "-L",
                     sysroot.string(),
                     "-E",
                     "LD_PRELOAD=libAetherUnityCompatibility.so",
                     "-E",
                     "LD_LIBRARY_PATH=" + lib + ":" + lib +
                         "/pulseaudio:" + mono,
                     "-E",
                     "LIBGL_DRIVERS_PATH=" + lib + "/dri",
                     "-E",
                     "GCONV_PATH=" + lib + "/gconv" };
        } else {
            auto libraries = (root / "lib").string() + ":" +
                root.parent_path().string() + ":" + mono;
            if(const auto *original = std::getenv("LD_LIBRARY_PATH");
               original && *original)
                libraries += ":" + std::string(original);
            setenv("LD_LIBRARY_PATH", libraries.c_str(), 1);
            auto preload = (root / "lib/libAetherUnityCompatibility.so").string();
            if (const auto *existing = std::getenv("LD_PRELOAD"); existing && *existing)
                preload += ":" + std::string(existing);
            setenv("LD_PRELOAD", preload.c_str(), 1);
        }
        args.insert(args.end(),
                    { "./Player", "-force-glcore", "-show-screen-selector", "0",
                      "-screen-fullscreen", "0", "-logFile", log });
        std::vector<char *> command;
        for(auto &arg : args)
            command.push_back(arg.data());
        command.push_back(nullptr);
        Write(state, "running");
        execv(command[0], command.data());
        throw std::system_error(errno, std::generic_category(),
                                "Starting the Unity player");
    } catch(const std::exception &error) {
        std::cerr << error.what() << '\n';
        try {
            Write(state, std::string("error\n") + error.what());
        } catch(const std::exception &) {
        }
        return 1;
    }
}

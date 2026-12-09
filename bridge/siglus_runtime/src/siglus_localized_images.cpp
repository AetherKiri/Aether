#include "siglus_localized_images.h"
#include "siglus_ffi.h"

#include <cstring>
#include <map>
#include <set>

namespace aetherkiri::siglus {
namespace {
std::string Lower(std::string value) {
    for(char &ch : value)
        if(ch >= 'A' && ch <= 'Z') ch += 'a' - 'A';
    return value;
}
}

void LocalizedImages::Open(void *game, const std::filesystem::path &root) {
    packages_.clear();
    std::error_code ec;
    std::map<std::string, std::filesystem::path> files;
    for(std::filesystem::directory_iterator it(root, ec), end; !ec && it != end; it.increment(ec)) {
        auto ext = Lower(it->path().extension().string());
        if((ext == ".exe" || ext == ".cpk") && it->is_regular_file(ec))
            files.emplace(Lower(it->path().filename().string()), it->path());
    }
    if(!files.count("gameexe.cpk") || !files.count("scene.cpk")) return;
    std::set<std::filesystem::path> mounted;
    for(const auto &[name, exe] : files) {
        if(Lower(exe.extension().string()) != ".exe") continue;
        std::string error;
        auto launcher = Package::OpenExecutable(exe, error);
        if(!launcher) continue;
        for(const auto &archive : launcher->ExternalArchives()) {
            auto found = files.find(Lower(archive));
            if(found == files.end() || Lower(found->second.extension().string()) != ".cpk" ||
               !mounted.insert(found->second).second) continue;
            if(auto pack = Package::OpenFile(found->second, error))
                packages_.push_back(std::move(pack));
        }
    }
    if(!packages_.empty()) siglus_ak_set_image_reader(game, this, Read);
}

int64_t LocalizedImages::Read(void *context, const char *name, uint8_t *out, size_t capacity) {
    auto &images = *static_cast<LocalizedImages *>(context);
    for(const auto &package : images.packages_) {
        const auto index = package->Find(name);
        if(!index) continue;
        auto size = package->Entries()[*index].size;
        if(!out) return size;
        if(capacity < size) return -1;
        std::string error;
        const auto bytes = package->Read(*index, error);
        if(!bytes || bytes->size() != size) return -1;
        std::memcpy(out, bytes->data(), size);
        return size;
    }
    return 0;
}
}

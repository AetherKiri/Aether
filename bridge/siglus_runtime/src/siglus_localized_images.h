#pragma once
#include "resource_archive/virtual_box.h"

namespace aetherkiri::siglus {

class LocalizedImages {
    using Package = resources::VirtualBoxPackage;
    std::vector<std::shared_ptr<const Package>> packages_;

public:
    void Open(void *game, const std::filesystem::path &root);
    static int64_t Read(void *context, const char *name, uint8_t *out, size_t capacity);
};

}

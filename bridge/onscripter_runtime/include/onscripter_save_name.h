#pragma once

#include <string_view>

namespace aetherkiri::onscripter {

static inline bool IsOnsSaveName(std::string_view name) {
    if (name == "envdata" || name == "gloval.sav" ||
        name == "kidoku.dat" || name == "NScrllog.dat" ||
        name == "NScrflog.dat" || name == "stdout.txt" || name == "stderr.txt") {
        return true;
    }
    if (name.size() <= 8 || name.compare(0, 4, "save") != 0 ||
        name.compare(name.size() - 4, 4, ".dat") != 0) return false;
    return name.substr(4, name.size() - 8).find_first_not_of("0123456789") == name.npos;
}

} // namespace aetherkiri::onscripter

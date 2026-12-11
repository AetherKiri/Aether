#pragma once

#include <filesystem>
#include <mutex>
#include <stdexcept>
#include <string>
#include <nlohmann/json.hpp>

namespace aether::xsystem::journal {
namespace fs = std::filesystem;
using Json = nlohmann::json;
inline constexpr auto store_name = ".aether-mods";
inline constexpr std::size_t max_files = 100000;
extern std::mutex operation_mutex;

struct Failure : std::runtime_error {
    std::string code;
    Failure(std::string c, const std::string &detail = {})
        : std::runtime_error(detail), code(std::move(c)) {}
};

std::string lower(std::string value);
bool path_exists(const fs::path &path);
std::string relative_name(const fs::path &path);
fs::path relative_path(const std::string &raw);
fs::path checked(const fs::path &root, const fs::path &relative);
bool protected_path(const fs::path &path);
void copy_contents(const fs::path &source, const fs::path &destination);
void publish(const fs::path &source, const fs::path &destination, const fs::path &temporary);
Json read_json(const fs::path &file);
void write_json(const fs::path &file, const Json &value);
bool valid_id(const std::string &id);
Json empty_manifest();
void validate_manifest(const Json &manifest);
void prune(const fs::path &store, const Json &manifest);
void recover(const fs::path &root, const fs::path &store);
}

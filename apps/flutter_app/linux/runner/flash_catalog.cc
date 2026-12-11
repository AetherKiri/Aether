#include "flash_catalog.h"

#include "aether/native_host/video_catalog.h"

#include <glib.h>

#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

#include <algorithm>
#include <fstream>
#include <memory>
#include <set>

namespace {
namespace fs = std::filesystem;
using nlohmann::json;

constexpr auto kUnavailable = "video_location_unavailable";

class CatalogLock {
 public:
  explicit CatalogLock(const fs::path& index) {
    const auto directory = index.parent_path();
    if (g_mkdir_with_parents(directory.c_str(), 0700) != 0) {
      throw FlashCatalogError(kUnavailable);
    }
    fd_ = ::open((directory / "flash.lock").c_str(), O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_RDWR, 0600);
    if (fd_ >= 0 && ::flock(fd_, LOCK_EX) == 0) return;
    if (fd_ >= 0) ::close(fd_);
    throw FlashCatalogError(kUnavailable);
  }

  ~CatalogLock() { ::close(fd_); }
  CatalogLock(const CatalogLock&) = delete;
  CatalogLock& operator=(const CatalogLock&) = delete;

 private:
  int fd_;
};

json scan(const std::string& root, const std::string& relative, aether_video_query query) {
  std::unique_ptr<char, decltype(&aether_video_catalog_free)> entries(
      aether_flash_catalog(root.c_str(), relative.c_str(), query), aether_video_catalog_free);
  if (!entries) throw FlashCatalogError(kUnavailable);
  return json::parse(entries.get());
}

json read_json(const fs::path& path, json fallback) {
  std::ifstream file(path);
  if (!file) {
    if (fs::exists(path)) throw FlashCatalogError(kUnavailable);
    return fallback;
  }
  return json::parse(file);
}

json read_legacy_json(const fs::path& path) {
  // The Godot catalog can be rewritten while Flutter is opening. A later
  // refresh can read the complete file without blocking the new catalog.
  std::ifstream file(path);
  return file ? json::parse(file, nullptr, false) : json(nullptr);
}

std::string source_root(const json& state, const std::string& source) {
  // The shared catalog needs the registered path, even when the caller sends
  // a well-formed but unregistered absolute path.
  if (source.empty() || std::find(state["sources"].begin(), state["sources"].end(), source) ==
                           state["sources"].end()) {
    throw FlashCatalogError(kUnavailable);
  }
  return source;
}

bool hidden(const json& state, const json& entry) {
  if (entry.at("isDirectory").get<bool>()) return false;
  const auto it = state["hidden"].find(entry.at("path").get<std::string>());
  return it != state["hidden"].end() && it->is_number() &&
         it->get<int64_t>() == entry.at("modified").get<int64_t>();
}

std::string fold(const std::string& text) {
  g_autofree char* result = g_utf8_casefold(text.c_str(), -1);
  return result;
}

std::string sort_key(const std::string& text) {
  g_autofree char* result = g_utf8_collate_key_for_filename(text.c_str(), -1);
  return result;
}

bool less(const json& left, const json& right) {
  if (left["isDirectory"] != right["isDirectory"]) return left["isDirectory"].get<bool>();
  const auto l = sort_key(fold(left["name"].get<std::string>()));
  const auto r = sort_key(fold(right["name"].get<std::string>()));
  if (l != r) return l < r;
  return left["path"].get<std::string>() < right["path"].get<std::string>();
}
}  // namespace

FlashCatalogError::FlashCatalogError(const char* code) : std::runtime_error(code), code_(code) {}

FlashCatalog::FlashCatalog(const char* user_data)
    : index_(fs::path(user_data) / "aether-flutter/flash.json"),
      legacy_bank_(fs::path(user_data) / "godot/app_userdata/AetherKiri/flash_saves") {}

json FlashCatalog::load() const {
  if (fs::exists(index_)) {
    auto state = read_json(index_, nullptr);
    if (!state.is_object() || !state.contains("sources") || !state["sources"].is_array() ||
        !state.contains("hidden") || !state["hidden"].is_object()) {
      throw FlashCatalogError(kUnavailable);
    }
    return state;
  }
  // Seed the first Flutter catalog from the Godot desktop read-only files.
  // Later catalog edits are independent; the two hosts still share saves.
  const auto godot = legacy_bank_.parent_path();
  auto sources = json::array();
  auto entries = read_legacy_json(godot / "aether_flash.json");
  if (entries.is_array()) {
    for (const auto& entry : entries) {
      if (!entry.is_object() || !entry.contains("path") || !entry["path"].is_string()) continue;
      const auto path = fs::path(entry["path"].get<std::string>()).lexically_normal();
      if (path.is_absolute()) sources.push_back(path.string());
    }
  }
  auto hidden_entries = read_legacy_json(godot / "aether_flash_hidden.json");
  return {{"sources", std::move(sources)},
          {"hidden", hidden_entries.is_object() ? std::move(hidden_entries) : json::object()}};
}

void FlashCatalog::save(const json& state) const {
  const auto data = state.dump();
  if (!g_file_set_contents_full(index_.c_str(), data.c_str(), data.size(),
                                G_FILE_SET_CONTENTS_CONSISTENT, 0600, nullptr)) {
    throw FlashCatalogError(kUnavailable);
  }
}

json FlashCatalog::list(const std::string& source, const std::string& relative,
                        const std::string& query) const {
  const auto state = load();
  const auto text = fold(query);
  const auto mode = text.empty() ? AETHER_VIDEO_LIST : AETHER_VIDEO_SEARCH;
  auto entries = json::array();
  std::set<std::string> seen;
  const auto append = [&](const std::string& root, json rows) {
    for (auto& row : rows) {
      if (hidden(state, row)) continue;
      if (!text.empty() && fold(row["name"].get<std::string>()).find(text) == std::string::npos &&
          fold(row["fileName"].get<std::string>()).find(text) == std::string::npos) continue;
      if (!seen.insert(row["path"].get<std::string>()).second) continue;
      row["source"] = root;
      row["removable"] = row["relative"] == "" || !row["isDirectory"].get<bool>();
      entries.push_back(std::move(row));
    }
  };
  if (source.empty()) {
    for (const auto& root : state["sources"]) {
      if (!root.is_string()) continue;
      const auto path = root.get<std::string>();
      try {
        auto rows = scan(path, "", AETHER_VIDEO_INSPECT);
        const bool directory = !rows.empty() && rows.front()["isDirectory"].get<bool>();
        append(path, std::move(rows));
        if (directory && !text.empty()) append(path, scan(path, "", mode));
      } catch (const FlashCatalogError&) {
        // A registered external drive can be temporarily disconnected.
      }
    }
  } else {
    append(source, scan(source_root(state, source), relative, mode));
  }
  std::sort(entries.begin(), entries.end(), less);
  return entries;
}

void FlashCatalog::import(const std::string& path, bool directory) const {
  const auto root = fs::absolute(path).lexically_normal().string();
  const auto rows = scan(root, "", AETHER_VIDEO_INSPECT);
  if (rows.empty() || rows.front()["isDirectory"].get<bool>() != directory) {
    throw FlashCatalogError(directory ? kUnavailable : "unsupported_flash");
  }
  const CatalogLock lock(index_);
  auto state = load();
  auto& sources = state["sources"];
  if (std::find(sources.begin(), sources.end(), root) == sources.end()) sources.push_back(root);
  auto& hidden_entries = state["hidden"];
  const auto prefix = root.back() == '/' ? root : root + '/';
  for (auto it = hidden_entries.begin(); it != hidden_entries.end();) {
    if (it.key() == root || (directory && it.key().compare(0, prefix.size(), prefix) == 0)) {
      it = hidden_entries.erase(it);
    } else {
      ++it;
    }
  }
  save(state);
}

void FlashCatalog::remove(const std::string& source, const std::string& relative) const {
  const CatalogLock lock(index_);
  auto state = load();
  const auto root = source_root(state, source);
  const auto rows = scan(root, relative, AETHER_VIDEO_INSPECT);
  if (rows.empty() || (!relative.empty() && rows.front()["isDirectory"].get<bool>())) {
    throw FlashCatalogError(kUnavailable);
  }
  if (relative.empty()) {
    auto& sources = state["sources"];
    sources.erase(std::remove(sources.begin(), sources.end(), root), sources.end());
  }
  if (!rows.front()["isDirectory"].get<bool>()) {
    state["hidden"][rows.front()["path"].get<std::string>()] = rows.front()["modified"];
  }
  save(state);
}

fs::path FlashCatalog::movie(const std::string& source, const std::string& relative) const {
  const auto state = load();
  const auto rows = scan(source_root(state, source), relative, AETHER_VIDEO_INSPECT);
  if (rows.empty() || rows.front()["isDirectory"].get<bool>() || hidden(state, rows.front())) {
    throw FlashCatalogError(kUnavailable);
  }
  return fs::path(rows.front()["path"].get<std::string>());
}

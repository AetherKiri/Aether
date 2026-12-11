#ifndef AETHER_FLUTTER_LINUX_FLASH_CATALOG_H_
#define AETHER_FLUTTER_LINUX_FLASH_CATALOG_H_

#include <filesystem>
#include <stdexcept>
#include <string>

#include <nlohmann/json.hpp>

class FlashCatalogError : public std::runtime_error {
 public:
  explicit FlashCatalogError(const char* code);
  const char* code() const { return code_; }

 private:
  const char* code_;
};

// Used on the Flash worker. Imported locations are references to files on
// disk, so the original local save bank remains visible to both hosts.
class FlashCatalog {
 public:
  explicit FlashCatalog(const char* user_data);
  nlohmann::json list(const std::string& source, const std::string& relative,
                      const std::string& query) const;
  void import(const std::string& path, bool directory) const;
  void remove(const std::string& source, const std::string& relative) const;
  std::filesystem::path movie(const std::string& source, const std::string& relative) const;
  const std::filesystem::path& legacy_bank() const { return legacy_bank_; }

 private:
  nlohmann::json load() const;
  void save(const nlohmann::json& state) const;

  std::filesystem::path index_;
  std::filesystem::path legacy_bank_;
};

#endif  // AETHER_FLUTTER_LINUX_FLASH_CATALOG_H_

#pragma once

#include <atomic>
#include <string>

namespace aether::webdav {

// Synchronous, for the save worker only. local_path is an exported ZIP for
// upload, a fresh staging path for download, and unused for the connection test.
// Returns an empty string on success or a fixed error code suitable for the UI.
std::string transfer(const std::string &action, const std::string &server,
                     const std::string &directory, const std::string &username,
                     const std::string &password, const std::string &key,
                     const std::string &local_path, const std::string &ca_pem,
                     const std::atomic_bool *cancel = nullptr);

} // namespace aether::webdav

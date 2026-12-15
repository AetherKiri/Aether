#include "webdav_client.h"

#include <curl/curl.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <memory>
#include <random>
#include <sstream>
#include <vector>

namespace aether::webdav {
namespace {

constexpr curl_off_t max_archive = 1024 * 1024 * 1024;

// The server URL is already escaped. Only the user-entered backup directory
// consists of raw names. Never let a name rewrite the origin or supply a header.
bool collections(const std::string &server, const std::string &directory,
                 std::vector<std::string> &urls) {
    std::unique_ptr<CURLU, decltype(&curl_url_cleanup)> url(curl_url(), curl_url_cleanup);
    if (!url || server.compare(0, 8, "https://") != 0 || server.size() <= 8 ||
        server[8] == '/' || server.find_first_of("?#\\") != std::string::npos ||
        server.find('\0') != std::string::npos ||
        curl_url_set(url.get(), CURLUPART_URL, server.c_str(), CURLU_DISALLOW_USER) != CURLUE_OK)
        return false;

    urls.push_back(server.back() == '/' ? server : server + '/');
    if (directory.empty()) return true;
    if (directory.back() == '/' || directory.find('\\') != std::string::npos ||
        directory.find('\0') != std::string::npos) return false;
    std::istringstream path(directory);
    std::string part;
    while (std::getline(path, part, '/')) {
        if (part.empty() || part == "." || part == ".." || urls.size() > 32) return false;
        std::unique_ptr<char, decltype(&curl_free)> escaped(
            curl_easy_escape(nullptr, part.c_str(), 0), curl_free);
        if (!escaped) return false;
        urls.push_back(urls.back() + escaped.get() + '/');
    }
    return true;
}

struct Body {
    std::istream *source = nullptr;
    std::ostream *destination = nullptr;
    curl_off_t length = 0;
    curl_off_t received = 0;
    const char *error = nullptr;

    static size_t read(char *data, size_t size, size_t count, void *state) {
        auto &body = *static_cast<Body *>(state);
        body.source->read(data, size * count);
        if (body.source->bad() || !body.source->gcount()) {
            body.error = "read_failed";
            return CURL_READFUNC_ABORT;
        }
        return static_cast<size_t>(body.source->gcount());
    }

    static size_t write(char *data, size_t size, size_t count, void *state) {
        auto &body = *static_cast<Body *>(state);
        const auto bytes = size * count;
        body.received += bytes;
        if (body.received > max_archive) {
            body.error = "too_large";
            return 0;
        }
        if (body.destination) {
            if (!body.destination->write(data, bytes)) {
                body.error = "write_failed";
                return 0;
            }
        } else if (body.source) {
            // Compare the server's staging object with the original as it
            // streams in. Truncation at a chunk boundary is checked after GET.
            std::array<char, CURL_MAX_WRITE_SIZE> expected;
            if (bytes > expected.size() || !body.source->read(expected.data(), bytes) ||
                std::memcmp(data, expected.data(), bytes) != 0) {
                body.error = "webdav_verify";
                return 0;
            }
        }
        return bytes;
    }
};

struct Client {
    const std::string &username;
    const std::string &password;
    const std::string &ca_pem;
    const std::atomic_bool *cancel;
    bool probe;
    using Clock = std::chrono::steady_clock;
    Clock::time_point deadline = Clock::now() + std::chrono::seconds(30);
    long status = 0;
    std::unique_ptr<CURL, decltype(&curl_easy_cleanup)> handle{curl_easy_init(), curl_easy_cleanup};

    static int progress(void *data, curl_off_t, curl_off_t, curl_off_t, curl_off_t) {
        const auto *client = static_cast<const Client *>(data);
        return client->cancel && client->cancel->load();
    }

    std::string request(const std::string &method, const std::string &url, Body body = {},
                        const std::string &destination = {}) {
        status = 0;
        // A cancelled PUT or verification GET can still leave our staging
        // object on the server. Give cleanup its own short deadline.
        const bool cleanup = method == "DELETE";
        if (!cleanup && cancel && cancel->load()) return "webdav_network";
        long timeout = cleanup ? 3L : 1800L;
        if (probe && !cleanup) {
            const auto remaining = std::chrono::duration_cast<std::chrono::seconds>(deadline - Clock::now());
            if (remaining.count() < 1) return "webdav_network";
            timeout = (std::min)(timeout, static_cast<long>(remaining.count()));
        }
        CURL *curl = handle.get();
        curl_easy_reset(curl);
        curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
        curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT, 15L);
        curl_easy_setopt(curl, CURLOPT_LOW_SPEED_LIMIT, 1L);
        curl_easy_setopt(curl, CURLOPT_LOW_SPEED_TIME, 30L);
        curl_easy_setopt(curl, CURLOPT_TIMEOUT, timeout);
        curl_easy_setopt(curl, CURLOPT_XFERINFOFUNCTION, progress);
        curl_easy_setopt(curl, CURLOPT_XFERINFODATA, this);
        curl_easy_setopt(curl, CURLOPT_NOPROGRESS, cleanup ? 1L : 0L);
        curl_easy_setopt(curl, CURLOPT_PROTOCOLS_STR, "https");
        curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 0L);
        curl_easy_setopt(curl, CURLOPT_FAILONERROR, 1L);
        curl_easy_setopt(curl, CURLOPT_USERNAME, username.c_str());
        curl_easy_setopt(curl, CURLOPT_PASSWORD, password.c_str());
        curl_easy_setopt(curl, CURLOPT_URL, url.c_str());
        curl_easy_setopt(curl, CURLOPT_CUSTOMREQUEST, method.c_str());
        if (!ca_pem.empty()) {
            curl_blob roots{const_cast<char *>(ca_pem.data()), ca_pem.size(), CURL_BLOB_NOCOPY};
            if (curl_easy_setopt(curl, CURLOPT_CAINFO_BLOB, &roots) != CURLE_OK)
                return "webdav_network";
        }
        // A PUT must never take ownership of an existing temporary object.
        std::string target = "Destination: " + destination;
        curl_slist overwrite{const_cast<char *>(probe ? "Overwrite: F" : "Overwrite: T"), nullptr};
        curl_slist move{target.data(), &overwrite};
        curl_slist create{const_cast<char *>("If-None-Match: *"), nullptr};
        Body response;
        if (method == "PUT") {
            curl_easy_setopt(curl, CURLOPT_HTTPHEADER, &create);
            curl_easy_setopt(curl, CURLOPT_UPLOAD, 1L);
            curl_easy_setopt(curl, CURLOPT_INFILESIZE_LARGE, body.length);
            curl_easy_setopt(curl, CURLOPT_READFUNCTION, Body::read);
            curl_easy_setopt(curl, CURLOPT_READDATA, &body);
        } else if (method == "MOVE") {
            curl_easy_setopt(curl, CURLOPT_HTTPHEADER, &move);
        }
        curl_easy_setopt(curl, CURLOPT_MAXFILESIZE_LARGE, max_archive);
        curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, Body::write);
        curl_easy_setopt(curl, CURLOPT_WRITEDATA, method == "GET" ? &body : &response);
        const auto result = curl_easy_perform(curl);
        curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &status);
        if (status == 401 || status == 403) return "webdav_auth";
        if (status == 404 && body.destination) return "webdav_missing";
        if (method == "MKCOL" && status == 405) return {}; // Already created.
        if (body.error) return body.error;
        if (result == CURLE_FILESIZE_EXCEEDED) return "too_large";
        if (result != CURLE_OK) return "webdav_network";
        if (method == "GET") {
            if (status != 200) return "webdav_network";
            if (body.source && body.received != body.length) return "webdav_verify";
        } else if (status != 200 && status != 201 && status != 204) {
            // In particular a redirect, queued write or 207 is not success.
            return "webdav_network";
        }
        return {};
    }
};

std::string temporary_name() {
    static constexpr char hex[] = "0123456789abcdef";
    std::random_device entropy;
    std::string name = "aether-";
    for (int i = 0; i < 4; ++i) {
        auto bits = entropy();
        for (int n = 0; n < 8; ++n, bits >>= 4) name += hex[bits & 15];
    }
    return name + ".partial";
}

} // namespace

std::string transfer(const std::string &action, const std::string &server,
                     const std::string &directory, const std::string &username,
                     const std::string &password, const std::string &key,
                     const std::string &local_path, const std::string &ca_pem,
                     const std::atomic_bool *cancel) {
    static const auto initialized = curl_global_init(CURL_GLOBAL_DEFAULT);
    if (initialized != CURLE_OK) return "webdav_network";
    const bool probe = action == "test";
    std::vector<std::string> urls;
    if ((!probe && action != "upload" && action != "download") ||
        (!probe && (key.size() != 64 || key.find_first_not_of("0123456789abcdef") != std::string::npos)) ||
        username.empty() || username.find(':') != std::string::npos || password.empty() ||
        username.find('\0') != std::string::npos || password.find('\0') != std::string::npos ||
        !collections(server, directory, urls))
        return "webdav_config";

    Client client{username, password, ca_pem, cancel, probe};
    if (!client.handle) return "webdav_network";
    const auto path = std::filesystem::u8path(local_path);
    const auto archive = urls.back() + key + ".zip";
    if (action == "download") {
        std::error_code ec;
        if (std::filesystem::exists(path, ec) || ec) return "write_failed";
        std::ofstream output(path, std::ios::binary);
        if (!output) return "write_failed";
        auto error = client.request("GET", archive, {nullptr, &output});
        output.close();
        if (!output && error.empty()) error = "write_failed";
        if (!error.empty()) std::filesystem::remove(path, ec);
        return error;
    }

    std::ifstream input;
    std::istringstream sample("Aether WebDAV test");
    if (!probe) input.open(path, std::ios::binary);
    std::istream &source = probe ? static_cast<std::istream &>(sample) : input;
    source.seekg(0, std::ios::end);
    const curl_off_t length = source.tellg();
    if (length <= 0) return "read_failed";
    if (length > max_archive) return "too_large";
    source.seekg(0);

    for (size_t i = 1; i < urls.size(); ++i) {
        auto error = client.request("MKCOL", urls[i]);
        if (!error.empty()) return error;
    }
    const auto temp = urls.back() + temporary_name();
    const auto target = probe ? temp + ".test" : archive;
    Body body{&source, nullptr, length};
    auto error = client.request("PUT", temp, body);
    if (client.status == 412) return error; // This staging object belongs to someone else.
    if (error.empty()) {
        source.clear();
        source.seekg(0);
        error = client.request("GET", temp, body);
    }
    // Only publish an intact object. Never delete or PUT to the last good ZIP.
    if (error.empty()) error = client.request("MOVE", temp, {}, target);
    if (!error.empty()) client.request("DELETE", temp);
    else if (probe) error = client.request("DELETE", target);
    return error;
}

} // namespace aether::webdav

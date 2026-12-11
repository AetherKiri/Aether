#pragma once

#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/evp.h>
#endif

#include <array>
#include <memory>
#include <string>
#include <string_view>

namespace aether::native_host {

class Sha256 {
public:
#ifdef __APPLE__
    Sha256() : valid_(CC_SHA256_Init(&context_) == 1) {}
#else
    Sha256() : valid_(context_ && EVP_DigestInit_ex(context_.get(), EVP_sha256(), nullptr) == 1) {}
#endif

    bool Update(const char *data, size_t size) {
#ifdef __APPLE__
        return valid_ && CC_SHA256_Update(&context_, data, static_cast<CC_LONG>(size)) == 1;
#else
        return valid_ && EVP_DigestUpdate(context_.get(), data, size) == 1;
#endif
    }

    std::string Finish() {
        if (!valid_) return {};
        std::array<unsigned char, 32> digest{};
#ifdef __APPLE__
        if (CC_SHA256_Final(digest.data(), &context_) != 1) return {};
#else
        unsigned int length = 0;
        if (EVP_DigestFinal_ex(context_.get(), digest.data(), &length) != 1 || length != digest.size()) return {};
#endif
        constexpr std::string_view hex = "0123456789abcdef";
        std::string text;
        text.reserve(64);
        for (auto byte : digest) {
            text.push_back(hex[byte >> 4]);
            text.push_back(hex[byte & 15]);
        }
        return text;
    }

private:
#ifdef __APPLE__
    CC_SHA256_CTX context_{};
#else
    std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> context_{EVP_MD_CTX_new(), EVP_MD_CTX_free};
#endif
    bool valid_;
};

inline std::string SaveDigest(std::string_view value) {
    Sha256 hash;
    return hash.Update(value.data(), value.size()) ? hash.Finish() : "";
}

} // namespace aether::native_host

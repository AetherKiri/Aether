#pragma once

#include <cstdint>
#include <functional>
#include <memory>
#include <string>

class KrkrDapServer final {
public:
    KrkrDapServer(uint16_t requested_port,
                  std::function<std::string(const std::string&)> evaluate_on_tjs_thread);
    ~KrkrDapServer();

    KrkrDapServer(const KrkrDapServer&) = delete;
    KrkrDapServer& operator=(const KrkrDapServer&) = delete;
    KrkrDapServer(KrkrDapServer&&) = delete;
    KrkrDapServer& operator=(KrkrDapServer&&) = delete;

    uint16_t port() const;

private:
    class Impl;
    std::unique_ptr<Impl> impl_;
};

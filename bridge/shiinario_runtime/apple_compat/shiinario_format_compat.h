#ifndef AETHER_SHIINARIO_FORMAT_COMPAT_H_
#define AETHER_SHIINARIO_FORMAT_COMPAT_H_

// Replacement for std::format on Apple deployment targets where libc++'s
// floating-point std::to_chars (used unconditionally by <format>) is unavailable
// (macOS < 13.3, iOS < 16.3). Covers the placeholder subset used by OpenShiina:
// {{, }}, {}, {:X}, {:x}, {:0NX}, {:0Nx}, {:d}, {:0Nd}, and {:.Nf}.

#include <cstdint>
#include <cstdio>
#include <string>
#include <string_view>
#include <type_traits>
#include <utility>

namespace aether_shiinario_fmt_detail {

inline std::string FormatSpec(std::string_view /*spec*/, const std::string &value) {
    return value;
}

template <class T>
std::string FormatInt(std::string_view spec, T value) {
    using D = std::decay_t<T>;
    if constexpr (std::is_same_v<D, bool>) {
        return value ? "true" : "false";
    } else if constexpr (std::is_same_v<D, char>) {
        return std::string(1, value);
    } else {
        bool upper = false;
        bool hex = false;
        bool zero_pad = false;
        int width = 0;

        size_t i = 0;
        if (i < spec.size() && spec[i] == '0') {
            zero_pad = true;
            ++i;
        }
        while (i < spec.size() && spec[i] >= '0' && spec[i] <= '9') {
            width = width * 10 + (spec[i] - '0');
            ++i;
        }
        if (i < spec.size()) {
            if (spec[i] == 'X') {
                hex = true;
                upper = true;
            } else if (spec[i] == 'x') {
                hex = true;
            }
        }

        char out[64];
        if (hex) {
            using U = std::make_unsigned_t<D>;
            const auto uval = static_cast<unsigned long long>(static_cast<U>(value));
            if (zero_pad) {
                std::snprintf(out, sizeof(out), upper ? "%0*llX" : "%0*llx", width, uval);
            } else {
                std::snprintf(out, sizeof(out), upper ? "%*llX" : "%*llx", width, uval);
            }
            return out;
        }
        if constexpr (std::is_signed_v<D>) {
            const auto sval = static_cast<long long>(value);
            if (zero_pad) {
                std::snprintf(out, sizeof(out), "%0*lld", width, sval);
            } else {
                std::snprintf(out, sizeof(out), "%*lld", width, sval);
            }
        } else {
            const auto uval = static_cast<unsigned long long>(value);
            if (zero_pad) {
                std::snprintf(out, sizeof(out), "%0*llu", width, uval);
            } else {
                std::snprintf(out, sizeof(out), "%*llu", width, uval);
            }
        }
        return out;
    }
}

template <class T>
std::string FormatFloat(std::string_view spec, T value) {
    int precision = -1;
    bool fixed = false;
    const size_t dot = spec.find('.');
    if (dot != std::string_view::npos) {
        precision = 0;
        size_t i = dot + 1;
        while (i < spec.size() && spec[i] >= '0' && spec[i] <= '9') {
            precision = precision * 10 + (spec[i] - '0');
            ++i;
        }
        if (i < spec.size() && (spec[i] == 'f' || spec[i] == 'F')) {
            fixed = true;
        }
    }
    char out[128];
    if (fixed && precision >= 0) {
        std::snprintf(out, sizeof(out), "%.*f", precision, static_cast<double>(value));
    } else {
        std::snprintf(out, sizeof(out), "%g", static_cast<double>(value));
    }
    return out;
}

template <class T>
std::string FormatOne(std::string_view spec, T &&arg) {
    using D = std::decay_t<T>;
    if constexpr (std::is_same_v<D, std::string>) {
        return FormatSpec(spec, arg);
    } else if constexpr (std::is_same_v<D, std::string_view>) {
        return FormatSpec(spec, std::string(arg));
    } else if constexpr (std::is_same_v<D, const char *> || std::is_same_v<D, char *>) {
        return FormatSpec(spec, arg ? std::string(arg) : std::string());
    } else if constexpr (std::is_floating_point_v<D>) {
        return FormatFloat(spec, arg);
    } else if constexpr (std::is_integral_v<D>) {
        return FormatInt(spec, arg);
    } else if constexpr (std::is_pointer_v<D>) {
        char out[64];
        std::snprintf(out, sizeof(out), "%p", static_cast<const void *>(arg));
        return FormatSpec(spec, out);
    } else {
        static_assert(std::is_integral_v<D> || std::is_floating_point_v<D>,
                      "Unsupported argument type in aether_shiinario_format");
        return {};
    }
}

inline void AppendTail(std::string &out, std::string_view fmt, size_t &pos) {
    while (pos < fmt.size()) {
        const char ch = fmt[pos++];
        if (ch == '{') {
            if (pos < fmt.size() && fmt[pos] == '{') {
                out.push_back('{');
                ++pos;
                continue;
            }
            const size_t close = fmt.find('}', pos);
            pos = close == std::string_view::npos ? fmt.size() : close + 1;
            continue;
        }
        if (ch == '}' && pos < fmt.size() && fmt[pos] == '}') {
            out.push_back('}');
            ++pos;
            continue;
        }
        out.push_back(ch);
    }
}

template <class First, class... Rest>
void FormatImpl(std::string &out, std::string_view fmt, size_t &pos, First &&first, Rest &&...rest) {
    while (pos < fmt.size()) {
        const char ch = fmt[pos++];
        if (ch == '{') {
            if (pos < fmt.size() && fmt[pos] == '{') {
                out.push_back('{');
                ++pos;
                continue;
            }
            const size_t close = fmt.find('}', pos);
            std::string_view spec;
            if (close != std::string_view::npos) {
                const std::string_view inner = fmt.substr(pos, close - pos);
                const size_t colon = inner.find(':');
                if (colon != std::string_view::npos) {
                    spec = inner.substr(colon + 1);
                }
                pos = close + 1;
            } else {
                pos = fmt.size();
            }
            out += FormatOne(spec, std::forward<First>(first));
            if constexpr (sizeof...(Rest) > 0) {
                FormatImpl(out, fmt, pos, std::forward<Rest>(rest)...);
            } else {
                AppendTail(out, fmt, pos);
            }
            return;
        }
        if (ch == '}' && pos < fmt.size() && fmt[pos] == '}') {
            out.push_back('}');
            ++pos;
            continue;
        }
        out.push_back(ch);
    }
}

} // namespace aether_shiinario_fmt_detail

template <class... Args>
inline std::string aether_shiinario_format(std::string_view fmt, Args &&...args) {
    std::string out;
    out.reserve(fmt.size() + sizeof...(Args) * 8);
    size_t pos = 0;
    if constexpr (sizeof...(Args) == 0) {
        aether_shiinario_fmt_detail::AppendTail(out, fmt, pos);
    } else {
        aether_shiinario_fmt_detail::FormatImpl(out, fmt, pos, std::forward<Args>(args)...);
    }
    return out;
}

#endif // AETHER_SHIINARIO_FORMAT_COMPAT_H_

#include "softpal_http.h"

#include <curl/curl.h>

#include <array>
#include <cstring>
#include <memory>

namespace {

struct ResponseBody {
  std::array<guchar, 2046> bytes;
  size_t size = 0;
};

size_t receive(char* data, size_t size, size_t count, void* user_data) {
  auto& body = *static_cast<ResponseBody*>(user_data);
  if (size != 0 && count > (body.bytes.size() - body.size) / size) return 0;
  const auto received = size * count;
  std::memcpy(body.bytes.data() + body.size, data, received);
  body.size += received;
  return received;
}

int cancelled(void* data, curl_off_t, curl_off_t, curl_off_t, curl_off_t) {
  return g_cancellable_is_cancelled(static_cast<GCancellable*>(data));
}

bool allow_http(CURL* curl) {
#if LIBCURL_VERSION_NUM >= 0x075500
  return curl_easy_setopt(curl, CURLOPT_PROTOCOLS_STR, "http,https") == CURLE_OK &&
         curl_easy_setopt(curl, CURLOPT_REDIR_PROTOCOLS_STR, "http,https") == CURLE_OK;
#else
  constexpr long protocols = CURLPROTO_HTTP | CURLPROTO_HTTPS;
  return curl_easy_setopt(curl, CURLOPT_PROTOCOLS, protocols) == CURLE_OK &&
         curl_easy_setopt(curl, CURLOPT_REDIR_PROTOCOLS, protocols) == CURLE_OK;
#endif
}

}  // namespace

gchar* softpal_http_get(const char* url, GCancellable* cancellable) {
  if (!url || !*url) return g_strdup("ok=0");
  g_autoptr(GUri) uri = g_uri_parse(url, G_URI_FLAGS_NONE, nullptr);
  const char* scheme = uri ? g_uri_get_scheme(uri) : nullptr;
  const char* host = uri ? g_uri_get_host(uri) : nullptr;
  if (!host || !*host || (g_strcmp0(scheme, "http") && g_strcmp0(scheme, "https")) ||
      g_cancellable_is_cancelled(cancellable)) return g_strdup("ok=0");

  static const auto initialized = curl_global_init(CURL_GLOBAL_DEFAULT);
  if (initialized != CURLE_OK) return g_strdup("ok=0");
  const std::unique_ptr<CURL, decltype(&curl_easy_cleanup)> curl(curl_easy_init(), curl_easy_cleanup);
  const std::unique_ptr<curl_slist, decltype(&curl_slist_free_all)> headers(
      curl_slist_append(nullptr, "Accept-Encoding: identity"), curl_slist_free_all);
  if (!curl || !headers || !allow_http(curl.get())) return g_strdup("ok=0");

  ResponseBody body;
  curl_easy_setopt(curl.get(), CURLOPT_URL, url);
  curl_easy_setopt(curl.get(), CURLOPT_HTTPHEADER, headers.get());
  curl_easy_setopt(curl.get(), CURLOPT_FOLLOWLOCATION, 1L);
  curl_easy_setopt(curl.get(), CURLOPT_MAXREDIRS, 8L);
  curl_easy_setopt(curl.get(), CURLOPT_TIMEOUT, 15L);
  curl_easy_setopt(curl.get(), CURLOPT_NOSIGNAL, 1L);
  curl_easy_setopt(curl.get(), CURLOPT_WRITEFUNCTION, receive);
  curl_easy_setopt(curl.get(), CURLOPT_WRITEDATA, &body);
  curl_easy_setopt(curl.get(), CURLOPT_NOPROGRESS, 0L);
  curl_easy_setopt(curl.get(), CURLOPT_XFERINFOFUNCTION, cancelled);
  curl_easy_setopt(curl.get(), CURLOPT_XFERINFODATA, cancellable);
  long status = 0;
  if (curl_easy_perform(curl.get()) != CURLE_OK ||
      curl_easy_getinfo(curl.get(), CURLINFO_RESPONSE_CODE, &status) != CURLE_OK ||
      status < 200 || status >= 400 || g_cancellable_is_cancelled(cancellable)) return g_strdup("ok=0");

  g_autofree char* base64 = g_base64_encode(body.bytes.data(), body.size);
  g_autofree char* encoded = g_uri_escape_string(base64, nullptr, FALSE);
  return g_strconcat("ok=1&body=", encoded, nullptr);
}

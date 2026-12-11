#pragma once

#include <gio/gio.h>

// Returns a SoftPal response form. The caller releases it with g_free.
gchar* softpal_http_get(const char* url, GCancellable* cancellable);

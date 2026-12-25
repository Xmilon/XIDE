// libcurl's easy interface, loaded at run time (B7-ANISETTE). Ycode's Linux
// Apple Account requests use it with their own CA file: Foundation's
// URLSession on Linux has no per-session CA setting. The library is the one
// FoundationNetworking already links (libcurl.so.4), opened with dlopen so no
// curl headers are needed to build; option and info numbers are libcurl's
// stable public ABI (curl/curl.h, curl_easy_setopt(3)). Original Ycode code.
// On Windows the caller loads a libcurl and hands it over once, before anything
// else (`ycc_use_library`). On other systems every call fails.
#ifndef CYCODECURL_H
#define CYCODECURL_H
#include <stddef.h>

typedef size_t (*ycc_write_fn)(char *data, size_t size, size_t count, void *context);

/// Loads libcurl once; 0 when it is usable, -1 otherwise (`ycc_load_error`).
int ycc_load(void);
#if defined(_WIN32)
void ycc_use_library(void *library);
#endif
const char *ycc_load_error(void);

void *ycc_easy_init(void);
void ycc_easy_cleanup(void *handle);
/// `value` goes to libcurl as a C long, which has 32 bits on Windows.
int ycc_setopt_long(void *handle, int option, ptrdiff_t value);
int ycc_setopt_ptr(void *handle, int option, const void *value);
int ycc_setopt_fn(void *handle, int option, ycc_write_fn fn);
int ycc_perform(void *handle);
int ycc_getinfo_long(void *handle, int info, ptrdiff_t *value);
/// A socket has 64 bits on Windows and is an int elsewhere.
int ycc_getinfo_socket(void *handle, int info, ptrdiff_t *socket);
/// curl_easy_send / curl_easy_recv, for a CONNECT_ONLY handle (the WebSocket client).
int ycc_send(void *handle, const void *buffer, size_t length, size_t *sent);
int ycc_recv(void *handle, void *buffer, size_t length, size_t *received);
/// Hands each block of request header text libcurl sends (CURLINFO_HEADER_OUT,
/// through CURLOPT_DEBUGFUNCTION with CURLOPT_VERBOSE) to `sink`. The struct
/// must stay valid until the transfer ends.
typedef void (*ycc_header_sink)(const char *data, size_t size, void *context);
typedef struct {
    ycc_header_sink sink;
    void *context;
} ycc_trace;
int ycc_trace_headers(void *handle, ycc_trace *trace);
const char *ycc_strerror(int code);
void *ycc_slist_append(void *list, const char *string);
void ycc_slist_free_all(void *list);

#endif

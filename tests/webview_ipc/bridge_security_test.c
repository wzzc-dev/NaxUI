#if defined(__APPLE__)
#if !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE 1
#endif
#elif !defined(_WIN32) && !defined(_DEFAULT_SOURCE)
#define _DEFAULT_SOURCE 1
#endif

#include "bridge.h"
#include "generated/bridge_generated.h"

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#ifndef _WIN32

static int failures;

#define CHECK(condition, label)                                                \
    do {                                                                       \
        if (!(condition)) {                                                    \
            fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, label);    \
            failures++;                                                        \
        }                                                                      \
    } while (0)

static const char *slash(const char *base, const char *leaf,
                         char *out, size_t out_len) {
    snprintf(out, out_len, "%s/%s", base, leaf);
    return out;
}

static void make_dir(const char *path) {
    if (mkdir(path, 0700) != 0 && errno != EEXIST) {
        fprintf(stderr, "mkdir failed for %s: %s\n", path, strerror(errno));
        exit(2);
    }
}

static void write_file(const char *path, const char *text) {
    FILE *file = fopen(path, "wb");
    if (!file) {
        fprintf(stderr, "open failed for %s: %s\n", path, strerror(errno));
        exit(2);
    }
    fputs(text, file);
    fclose(file);
}

static void drain_all(wv_bridge *bridge) {
    while (wv_bridge_peek_outbound(bridge)) {
        wv_bridge_pop_outbound(bridge);
    }
}

static int drain_find(wv_bridge *bridge, const char *needle) {
    int found = 0;
    const char *message = NULL;
    while ((message = wv_bridge_peek_outbound(bridge)) != NULL) {
        if (strstr(message, needle)) found = 1;
        wv_bridge_pop_outbound(bridge);
    }
    return found;
}

static int drain_count(wv_bridge *bridge, const char *needle) {
    int count = 0;
    const char *message = NULL;
    while ((message = wv_bridge_peek_outbound(bridge)) != NULL) {
        if (strstr(message, needle)) count++;
        wv_bridge_pop_outbound(bridge);
    }
    return count;
}

static wv_receive_result send_text(wv_bridge *bridge, const char *text) {
    char error[WV_BRIDGE_MAX_REASON] = "";
    return wv_bridge_receive(bridge, text, strlen(text), error,
                             sizeof(error));
}

static const char *send_request(wv_bridge *bridge, const char *id,
                                const char *method, const char *payload) {
    static char message[4096];
    snprintf(message, sizeof(message),
             "{\"naxui\":1,\"kind\":\"request\",\"id\":\"%s\","
             "\"method\":\"%s\",\"payload\":%s}",
             id, method, payload);
    send_text(bridge, message);
    return message;
}

int main(void) {
    char temp[] = "/tmp/naxui-webview-bridge-XXXXXX";
    char *base = mkdtemp(temp);
    if (!base) {
        perror("mkdtemp");
        return 2;
    }
    char downloads[1024], print[1024], drops[1024], protocols[1024];
    char outside[1024];
    slash(base, "downloads", downloads, sizeof(downloads));
    slash(base, "print", print, sizeof(print));
    slash(base, "drops", drops, sizeof(drops));
    slash(base, "protocols", protocols, sizeof(protocols));
    slash(base, "outside", outside, sizeof(outside));
    make_dir(downloads);
    make_dir(print);
    make_dir(drops);
    make_dir(protocols);
    make_dir(outside);

    char path[2048];
    write_file(slash(outside, "secret.txt", path, sizeof(path)), "secret");
    write_file(slash(drops, "allowed.txt", path, sizeof(path)), "allowed");
    write_file(slash(protocols, "ok.txt", path, sizeof(path)), "ok");

    char drop_symlink[2048], protocol_symlink[2048], download_symlink[2048];
    slash(drops, "link.txt", drop_symlink, sizeof(drop_symlink));
    slash(protocols, "link.txt", protocol_symlink, sizeof(protocol_symlink));
    slash(downloads, "evil.bin", download_symlink, sizeof(download_symlink));
    char secret[2048];
    slash(outside, "secret.txt", secret, sizeof(secret));
    CHECK(symlink(secret, drop_symlink) == 0, "create drop symlink");
    CHECK(symlink(secret, protocol_symlink) == 0, "create protocol symlink");
    CHECK(symlink(secret, download_symlink) == 0,
          "create download symlink");

    wv_bridge *unconfigured = wv_bridge_new();
    CHECK(unconfigured != NULL, "allocation");
    char config_error[WV_BRIDGE_MAX_REASON] = "";
    CHECK(!wv_bridge_configure(unconfigured, "{", config_error,
                               sizeof(config_error)),
          "invalid policy rejected");
    CHECK(!wv_bridge_configured(unconfigured), "invalid policy stays closed");
    CHECK(!wv_bridge_check_url(unconfigured, "https://allowed.example/",
                               WV_URL_NAVIGATION, config_error,
                               sizeof(config_error)),
          "unconfigured navigation denied");
    wv_bridge_free(unconfigured);

    char policy[16000];
    snprintf(
        policy, sizeof(policy),
        "{"
        "\"version\":1,"
        "\"bridge\":{\"maxMessageBytes\":65536},"
        "\"navigation\":{\"schemes\":[\"https\",\"naxui\"],"
        "\"origins\":[\"https://allowed.example\"]},"
        "\"external\":{\"open\":true,\"schemes\":[\"https\",\"mailto\"]},"
        "\"downloads\":{\"root\":\"%s\","
        "\"origins\":[\"https://downloads.example\"],\"maxBytes\":1024},"
        "\"print\":{\"root\":\"%s\"},"
        "\"drops\":{\"root\":\"%s\"},"
        "\"permissions\":{\"camera\":\"allow\",\"microphone\":\"deny\"},"
        "\"protocols\":[{\"scheme\":\"naxui\",\"root\":\"%s\"}]"
        "}",
        downloads, print, drops, protocols);
    wv_bridge *bridge = wv_bridge_new();
    CHECK(bridge != NULL, "allocation");
    wv_bridge_set_platform(bridge, "test");
    CHECK(wv_bridge_configure(bridge, policy, config_error,
                              sizeof(config_error)),
          "valid policy accepted");
    if (config_error[0]) {
        fprintf(stderr, "policy error: %s\npolicy: %s\n", config_error, policy);
    }
    CHECK(wv_bridge_configured(bridge), "policy configured");

    char reason[WV_BRIDGE_MAX_REASON] = "";
    CHECK(wv_bridge_check_url(bridge, "https://allowed.example/page",
                              WV_URL_NAVIGATION, reason, sizeof(reason)),
          "allowed navigation origin");
    CHECK(!wv_bridge_check_url(bridge, "https://evil.example/page",
                               WV_URL_NAVIGATION, reason, sizeof(reason)),
          "disallowed navigation origin");
    CHECK(!wv_bridge_check_url(bridge, "https://allowed.example.evil/page",
                               WV_URL_NAVIGATION, reason, sizeof(reason)),
          "origin suffix spoof denied");
    CHECK(!wv_bridge_check_url(bridge, "javascript:alert(1)",
                               WV_URL_NAVIGATION, reason, sizeof(reason)),
          "javascript scheme denied");
    CHECK(!wv_bridge_check_url(bridge, "file:///etc/passwd",
                               WV_URL_NAVIGATION, reason, sizeof(reason)),
          "file scheme denied");
    CHECK(!wv_bridge_check_url(bridge, "https://allowed.example\\@evil/",
                               WV_URL_NAVIGATION, reason, sizeof(reason)),
          "backslash URL denied");
    CHECK(!wv_bridge_check_url(bridge, "naxui:opaque",
                               WV_URL_NAVIGATION, reason, sizeof(reason)),
          "opaque navigation denied");
    CHECK(wv_bridge_check_url(bridge, "naxui://app/index.html",
                              WV_URL_NAVIGATION, reason, sizeof(reason)),
          "allowlisted custom scheme");
    CHECK(wv_bridge_external_open_enabled(bridge), "external open enabled");
    CHECK(wv_bridge_check_url(bridge, "https://other.example/path",
                              WV_URL_EXTERNAL, reason, sizeof(reason)),
          "external https allowlisted by scheme");
    CHECK(wv_bridge_check_url(bridge, "mailto:user@example.com",
                              WV_URL_EXTERNAL, reason, sizeof(reason)),
          "external mailto allowlisted");
    CHECK(!wv_bridge_check_url(bridge, "mailto:",
                               WV_URL_EXTERNAL, reason, sizeof(reason)),
          "empty external target denied");
    CHECK(!wv_bridge_check_url(bridge, "ftp://other.example/file",
                               WV_URL_EXTERNAL, reason, sizeof(reason)),
          "external scheme not allowlisted");

    CHECK(wv_bridge_check_download_url(
              bridge, "https://downloads.example/file.zip", reason,
              sizeof(reason)),
          "allowed download origin");
    CHECK(!wv_bridge_check_download_url(
              bridge, "https://evil.example/file.zip", reason,
              sizeof(reason)),
          "disallowed download origin");
    CHECK(!wv_bridge_check_download_url(
              bridge, "https://downloads.example@evil.example/file.zip",
              reason, sizeof(reason)),
          "download userinfo denied");
    CHECK(!wv_bridge_check_download_url(bridge, "http://downloads.example/f",
                                        reason, sizeof(reason)),
          "download scheme origin mismatch");

    CHECK(wv_bridge_check_permission(bridge, "camera"),
          "camera permission allowed");
    CHECK(!wv_bridge_check_permission(bridge, "microphone"),
          "microphone permission denied");
    CHECK(!wv_bridge_check_permission(bridge, "notifications"),
          "permission absent from policy denied");
    CHECK(!wv_bridge_check_permission(bridge, "bogus"),
          "unsupported permission denied");

    char destination[WV_BRIDGE_MAX_PATH] = "";
    CHECK(wv_bridge_resolve_file(bridge, WV_RESOLVE_DOWNLOAD, "ok.bin",
                                 destination, sizeof(destination), reason,
                                 sizeof(reason)),
          "download destination allowed");
    CHECK(strstr(destination, "/downloads/ok.bin") != NULL,
          "download destination stays under root");
    CHECK(!wv_bridge_resolve_file(bridge, WV_RESOLVE_DOWNLOAD,
                                  "../escape.bin", destination,
                                  sizeof(destination), reason,
                                  sizeof(reason)),
          "download traversal denied");
    CHECK(!wv_bridge_resolve_file(bridge, WV_RESOLVE_DOWNLOAD, "evil.bin",
                                  destination, sizeof(destination), reason,
                                  sizeof(reason)),
          "download symlink denied");
    CHECK(wv_bridge_resolve_file(bridge, WV_RESOLVE_PRINT, "report.pdf",
                                 destination, sizeof(destination), reason,
                                 sizeof(reason)),
          "print destination allowed");

    CHECK(wv_test_path_within_root(drops, drop_symlink) == 0,
          "symlink escape detected");
    CHECK(wv_bridge_resolve_protocol_path(bridge, "naxui", "/ok.txt", path,
                                          sizeof(path), reason,
                                          sizeof(reason)),
          "protocol path allowed");
    CHECK(!wv_bridge_resolve_protocol_path(bridge, "naxui",
                                           "/%2e%2e/secret.txt", path,
                                           sizeof(path), reason,
                                           sizeof(reason)),
          "encoded protocol traversal denied");
    CHECK(!wv_bridge_resolve_protocol_path(bridge, "naxui", "/link.txt",
                                           path, sizeof(path), reason,
                                           sizeof(reason)),
          "protocol symlink denied");
    CHECK(!wv_bridge_resolve_protocol_path(bridge, "naxui",
                                           "/etc/passwd", path,
                                           sizeof(path), reason,
                                           sizeof(reason)),
          "absolute protocol escape denied");
    CHECK(!wv_bridge_resolve_protocol_path(bridge, "missing", "/ok.txt",
                                           path, sizeof(path), reason,
                                           sizeof(reason)),
          "unknown protocol scheme denied");

    char allowed_drop[2048];
    slash(drops, "allowed.txt", allowed_drop, sizeof(allowed_drop));
    char drop_payload[4096];
    snprintf(drop_payload, sizeof(drop_payload),
             "{\"paths\":[\"%s\"]}", allowed_drop);
    CHECK(wv_bridge_deliver_drop_paths(bridge, drop_payload),
          "allowed drop path delivered");
    snprintf(drop_payload, sizeof(drop_payload),
             "{\"paths\":[\"%s\"]}", drop_symlink);
    CHECK(!wv_bridge_deliver_drop_paths(bridge, drop_payload),
          "drop symlink escape denied");
    CHECK(drain_find(bridge, "\"code\":\"PATH_REJECTED\""),
          "drop rejection is explicit");
    snprintf(drop_payload, sizeof(drop_payload),
             "{\"paths\":[\"%s/../outside/secret.txt\"]}", drops);
    CHECK(!wv_bridge_deliver_drop_paths(bridge, drop_payload),
          "drop traversal denied");
    CHECK(!wv_bridge_deliver_drop_paths(bridge, "{\"paths\":[]}"),
          "empty drop rejected");
    CHECK(!wv_bridge_deliver_drop_paths(bridge, "{\"paths\":\"x\"}"),
          "malformed drop rejected");
    drain_all(bridge);

    drain_all(bridge);
    CHECK(send_request(bridge, "r1", "bridge.info", "{}") != NULL,
          "bridge.info request");
    CHECK(drain_count(bridge, "\"id\":\"r1\",\"ok\":true") == 1,
          "bridge.info success response");
    CHECK(send_request(bridge, "r1", "bridge.info", "{}") != NULL,
          "duplicate request");
    CHECK(drain_find(bridge, "\"code\":\"DUPLICATE_REQUEST\""),
          "duplicate request explicit error");
    CHECK(drain_count(bridge, "\"id\":\"r1\",\"ok\":true") == 0,
          "duplicate request did not reuse id");

    send_request(bridge, "u1", "host.missing", "{}");
    CHECK(drain_find(bridge, "\"code\":\"UNKNOWN_METHOD\""),
          "unknown method explicit error");

    send_text(bridge,
              "{\"naxui\":1,\"kind\":\"request\",\"id\":\"bad id\","
              "\"method\":\"bridge.info\",\"payload\":{}}");
    CHECK(drain_find(bridge, "\"code\":\"INVALID_ID\""),
          "invalid id explicit error");

    send_request(bridge, "p1", "bridge.info", "[]");
    CHECK(drain_find(bridge, "\"code\":\"INVALID_PAYLOAD\""),
          "non-object request payload denied");

    drain_all(bridge);
    send_request(bridge, "host1", "host.ping", "{\"value\":\"ping\"}");
    const char *host_request = wv_bridge_take_host_request(bridge);
    CHECK(host_request && strstr(host_request, "\"method\":\"host.ping\""),
          "host method queued to host request queue");
    wv_bridge_pop_host_request(bridge);
    CHECK(wv_bridge_respond_ok(bridge, "host1", "{\"value\":\"pong\"}",
                               reason, sizeof(reason)) == 0,
          "host method explicit response");
    CHECK(drain_find(bridge, "\"id\":\"host1\",\"ok\":true"),
          "host method response delivered");

    send_text(bridge, "{\"naxui\":1,");
    CHECK(drain_find(bridge, "\"code\":\"INVALID_ENVELOPE\""),
          "malformed typed envelope denied");

    send_text(bridge,
              "{\"naxui\":2,\"kind\":\"request\",\"id\":\"v1\","
              "\"method\":\"bridge.info\",\"payload\":{}}");
    CHECK(drain_find(bridge, "\"code\":\"INVALID_PROTOCOL\""),
          "wrong protocol version denied");

    send_text(bridge,
              "{\"naxui\":1,\"kind\":\"other\",\"id\":\"k1\","
              "\"method\":\"bridge.info\",\"payload\":{}}");
    CHECK(drain_find(bridge, "\"code\":\"INVALID_KIND\""),
          "unknown envelope kind denied");

    send_text(bridge,
              "{\"naxui\":1,\"kind\":\"event\",\"event\":\"host.unknown\","
              "\"payload\":{}}");
    CHECK(drain_find(bridge, "\"code\":\"UNKNOWN_EVENT\""),
          "unknown event denied");

    send_text(bridge,
              "{\"naxui\":1,\"kind\":\"event\",\"event\":\"host.event\","
              "\"payload\":{}}");
    CHECK(drain_find(bridge, "\"code\":\"NOT_SUBSCRIBED\""),
          "unsubscribed event denied");

    CHECK(wv_bridge_subscribe_native(bridge, "host.event"),
          "native subscription");
    CHECK(send_text(bridge,
                    "{\"naxui\":1,\"kind\":\"event\",\"event\":"
                    "\"host.event\",\"payload\":{\"value\":1}}") ==
              WV_RECEIVE_EVENT,
          "subscribed native event accepted");
    const char *native_event = wv_bridge_take_native_event(bridge);
    CHECK(native_event && strstr(native_event, "\"value\":1"),
          "native event queue payload");
    wv_bridge_pop_native_event(bridge);
    CHECK(wv_bridge_unsubscribe_native(bridge, "host.event"),
          "native unsubscribe");

    CHECK(wv_bridge_subscribe_page(bridge, "host.event"),
          "page subscription");
    CHECK(wv_bridge_emit(bridge, "host.event", "{\"value\":2}"),
          "page event emitted only when subscribed");
    const char *page_event = wv_bridge_peek_outbound(bridge);
    CHECK(page_event && strstr(page_event, "\"value\":2"),
          "page event payload");
    wv_bridge_pop_outbound(bridge);
    CHECK(wv_bridge_unsubscribe_page(bridge, "host.event"),
          "page unsubscribe");
    CHECK(!wv_bridge_emit(bridge, "host.event", "{\"value\":3}"),
          "page event denied after unsubscribe");

    drain_all(bridge);
    unsigned long dropped_before = wv_bridge_dropped_count(bridge);
    CHECK(wv_bridge_subscribe_page(bridge, "host.event"),
          "page bounded subscription");
    for (int i = 0; i < 70; i++) {
        CHECK(wv_bridge_emit(bridge, "host.event", "{\"value\":4}"),
              "bounded page event accepted");
    }
    drain_all(bridge);
    CHECK(wv_bridge_dropped_count(bridge) > dropped_before,
          "bounded page queue reports drops");
    CHECK(wv_bridge_unsubscribe_page(bridge, "host.event"),
          "page bounded unsubscribe");

    dropped_before = wv_bridge_dropped_count(bridge);
    CHECK(wv_bridge_subscribe_native(bridge, "host.event"),
          "native bounded subscription");
    for (int i = 0; i < 70; i++) {
        CHECK(send_text(bridge,
                        "{\"naxui\":1,\"kind\":\"event\",\"event\":"
                        "\"host.event\",\"payload\":{\"value\":5}}") ==
                  WV_RECEIVE_EVENT,
              "bounded native event accepted");
    }
    while (wv_bridge_take_native_event(bridge)) {
        wv_bridge_pop_native_event(bridge);
    }
    CHECK(wv_bridge_dropped_count(bridge) > dropped_before,
          "bounded native queue reports drops");
    CHECK(wv_bridge_unsubscribe_native(bridge, "host.event"),
          "native bounded unsubscribe");

    send_request(bridge, "perm1", "permission.request",
                 "{\"permission\":\"camera\"}");
    CHECK(drain_find(bridge, "\"decision\":\"allow\""),
          "typed permission allow result");
    send_request(bridge, "perm2", "permission.request",
                 "{\"permission\":\"microphone\"}");
    CHECK(drain_find(bridge, "\"decision\":\"deny\""),
          "typed permission deny result");
    send_request(bridge, "perm3", "permission.request",
                 "{\"permission\":\"bogus\"}");
    CHECK(drain_find(bridge, "\"code\":\"UNSUPPORTED_PERMISSION\""),
          "typed unsupported permission error");

    wv_bridge *no_policy = wv_bridge_new();
    send_request(no_policy, "perm4", "permission.request",
                 "{\"permission\":\"camera\"}");
    CHECK(drain_find(no_policy, "\"decision\":\"deny\""),
          "permission without policy denies");
    wv_bridge_free(no_policy);

    snprintf(drop_payload, sizeof(drop_payload),
             "{\"paths\":[\"%s\"]}", allowed_drop);
    char drop_request[8192];
    snprintf(drop_request, sizeof(drop_request),
             "{\"naxui\":1,\"kind\":\"request\",\"id\":\"drop1\","
             "\"method\":\"files.drop\",\"payload\":%s}",
             drop_payload);
    CHECK(send_text(bridge, drop_request) == WV_RECEIVE_REQUEST,
          "typed drop request accepted");
    CHECK(drain_find(bridge, "\"id\":\"drop1\",\"ok\":true"),
          "typed drop explicit success");
    snprintf(drop_request, sizeof(drop_request),
             "{\"naxui\":1,\"kind\":\"request\",\"id\":\"drop2\","
             "\"method\":\"files.drop\",\"payload\":"
             "{\"paths\":[\"%s/../outside/secret.txt\"]}}",
             drops);
    send_text(bridge, drop_request);
    CHECK(drain_find(bridge, "\"code\":\"PATH_REJECTED\""),
          "typed drop traversal explicit error");

    drain_all(bridge);
    send_request(bridge, "nav1", "navigation.navigate",
                 "{\"url\":\"https://allowed.example/page\"}");
    const char *native_request = wv_bridge_take_native_request(bridge);
    CHECK(native_request && strstr(native_request, "\"id\":\"nav1\""),
          "allowed navigation queued to native");
    wv_bridge_pop_native_request(bridge);
    CHECK(wv_bridge_respond_ok(bridge, "nav1",
                               "{\"url\":\"https://allowed.example/page\"}",
                               reason, sizeof(reason)) == 0,
          "allowed navigation native response");
    CHECK(drain_find(bridge, "\"id\":\"nav1\",\"ok\":true"),
          "allowed navigation explicit response");

    send_request(bridge, "nav2", "navigation.navigate",
                 "{\"url\":\"https://evil.example/page\"}");
    CHECK(drain_find(bridge, "\"code\":\"NAVIGATION_DENIED\""),
          "typed disallowed navigation explicit error");
    CHECK(wv_bridge_take_native_request(bridge) == NULL,
          "denied navigation not queued to native");

    send_request(bridge, "dl1", "download.start",
                 "{\"url\":\"https://downloads.example/file.zip\","
                 "\"filename\":\"file.zip\"}");
    native_request = wv_bridge_take_native_request(bridge);
    CHECK(native_request && strstr(native_request, "\"id\":\"dl1\""),
          "allowed download queued to native");
    wv_bridge_pop_native_request(bridge);
    CHECK(wv_bridge_respond_ok(bridge, "dl1",
                               "{\"downloadId\":\"d1\",\"path\":\"/tmp/f\"}",
                               reason, sizeof(reason)) == 0,
          "allowed download native response");
    drain_all(bridge);
    send_request(bridge, "dl2", "download.start",
                 "{\"url\":\"https://evil.example/file.zip\","
                 "\"filename\":\"file.zip\"}");
    CHECK(drain_find(bridge, "\"code\":\"DOWNLOAD_ORIGIN_DENIED\""),
          "typed disallowed download origin error");
    send_request(bridge, "dl3", "download.start",
                 "{\"url\":\"https://downloads.example/file.zip\","
                 "\"filename\":\"../file.zip\"}");
    CHECK(drain_find(bridge, "\"code\":\"DOWNLOAD_REJECTED\""),
          "typed download traversal error");

    send_request(bridge, "print1", "print.pdf",
                 "{\"filename\":\"report.pdf\"}");
    native_request = wv_bridge_take_native_request(bridge);
    CHECK(native_request && strstr(native_request, "\"id\":\"print1\""),
          "print request queued");
    wv_bridge_pop_native_request(bridge);
    CHECK(wv_bridge_respond_ok(bridge, "print1",
                               "{\"path\":\"/tmp/report.pdf\",\"bytes\":10}",
                               reason, sizeof(reason)) == 0,
          "print native response");
    drain_all(bridge);
    send_request(bridge, "print2", "print.pdf",
                 "{\"filename\":\"../report.pdf\"}");
    CHECK(drain_find(bridge, "\"code\":\"PRINT_REJECTED\""),
          "print traversal error");
    send_request(bridge, "print3", "print.dialog", "{}");
    native_request = wv_bridge_take_native_request(bridge);
    CHECK(native_request && strstr(native_request, "\"id\":\"print3\""),
          "print dialog queued");
    wv_bridge_pop_native_request(bridge);
    CHECK(wv_bridge_respond_ok(bridge, "print3", "{\"started\":true}",
                               reason, sizeof(reason)) == 0,
          "print dialog native response");
    drain_all(bridge);

    char protocol_payload[4096];
    snprintf(protocol_payload, sizeof(protocol_payload),
             "{\"scheme\":\"naxui\",\"root\":\"%s\"}", protocols);
    send_request(bridge, "proto1", "protocol.register", protocol_payload);
    native_request = wv_bridge_take_native_request(bridge);
    CHECK(native_request && strstr(native_request, "\"id\":\"proto1\""),
          "allowed protocol registration queued");
    wv_bridge_pop_native_request(bridge);
    CHECK(wv_bridge_respond_ok(bridge, "proto1", protocol_payload, reason,
                               sizeof(reason)) == 0,
          "protocol native response");
    drain_all(bridge);
    send_request(bridge, "proto2", "protocol.register",
                 "{\"scheme\":\"naxui\",\"root\":\"/tmp\"}");
    CHECK(drain_find(bridge, "\"code\":\"POLICY_REJECTED\""),
          "protocol root mismatch error");

    drain_all(bridge);
    send_request(bridge, "late1", "bridge.info", "{}");
    drain_all(bridge);
    CHECK(wv_bridge_respond_ok(bridge, "late1", "{}", reason,
                               sizeof(reason)) == -3,
          "late response rejected");
    CHECK(drain_find(bridge, "\"code\":\"DUPLICATE_RESPONSE\""),
          "late response explicit error");
    CHECK(wv_bridge_respond_ok(bridge, "unknown", "{}", reason,
                               sizeof(reason)) == -2,
          "unknown request response rejected");
    CHECK(drain_find(bridge, "\"code\":\"UNKNOWN_REQUEST\""),
          "unknown response explicit error");
    CHECK(wv_bridge_respond_ok(bridge, "late1", "not-json", reason,
                               sizeof(reason)) == -1,
          "invalid result JSON rejected");

    char *oversized = (char *) malloc(NAXUI_SCHEMA_MAX_MESSAGE_BYTES + 2);
    CHECK(oversized != NULL, "oversized allocation");
    if (oversized) {
        memset(oversized, 'x', NAXUI_SCHEMA_MAX_MESSAGE_BYTES + 1);
        oversized[NAXUI_SCHEMA_MAX_MESSAGE_BYTES + 1] = 0;
        send_text(bridge, oversized);
        CHECK(drain_find(bridge, "\"code\":\"MESSAGE_TOO_LARGE\""),
              "oversized message explicit error");
        free(oversized);
    }

    wv_bridge_free(bridge);
    char cleanup[4096];
    snprintf(cleanup, sizeof(cleanup), "rm -rf -- '%s'", base);
    CHECK(system(cleanup) == 0, "cleanup temp root");

    if (failures) {
        fprintf(stderr, "FAILED: %d bridge security assertion(s)\n", failures);
        return 1;
    }
    printf("PASS: webview bridge security and policy tests\n");
    return 0;
}

#else

int main(void) {
    printf("SKIP: webview bridge policy tests use POSIX symlink fixtures\n");
    return 0;
}

#endif

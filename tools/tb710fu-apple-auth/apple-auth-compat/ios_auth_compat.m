/*
 * ios_auth_compat.m -- UniXNU standalone iOS/iPadOS Apple ID, iCloud & APNs
 * compatibility dylib (/usr/lib/libunixnu_ios_auth_compat.dylib).
 *
 * Adapted modularly from nx789j-hakios-ios26 (userland/inject_store26.m) for
 * stock non-jailbroken UniXNU iOS/iPadOS kernels (zero Substrate dependency):
 *   1. Non-SEP Keychain protection-class mapping (akpu / SecAccessControl -> cku)
 *      via Darwin DYLD_INTERPOSE on SecItemAdd / SecItemUpdate.
 *   2. Default-on loopback Anisette-v3 relay (unixnu-anisetted on 127.0.0.1:6969),
 *      GSA 4-tuple alignment (gsa.apple.com / gsas.apple.com / idmsa.apple.com),
 *      AIASSession Request.cpd alignment, and BAA VM/process exemption.
 *   3. Strict HTTPS *.icloud.com header alignment, AppleAccount Absinthe skip,
 *      and AADeviceProvisioningSession relay.
 *   4. cdpd non-SEP interactive CDP/Octagon UI prompt short-circuit (strictly cdpd).
 *   5. cloudd Personal Persona normalization, *.icloud.com C2 header alignment,
 *      and *.icloud-content.com HTTP/3 guard (strictly cloudd).
 *   6. apsd default-on BAA opt-out & standalone PKCS#12 client identity loader
 *      (PART 4F, strictly apsd) + akd APNs fast-nil / cmd=100 guard / token file.
 *
 * Enabled by default with zero pre-created files. Create
 * /private/var/db/unixnu-auth/disable_auth_compat to opt out completely, or
 * place a custom loopback URL (or "off") in /private/var/db/unixnu-auth/anisette_url.txt.
 */

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <IOKit/IOKitLib.h>
#import <dispatch/dispatch.h>
#import <objc/message.h>
#import <objc/runtime.h>

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "anisetted/unixnu_anisette_util.h"

#define UNIXNU_AUTH_STATE_DIR            "/private/var/db/unixnu-auth"
#define UNIXNU_AUTH_DISABLE_PATH         "/private/var/db/unixnu-auth/disable_auth_compat"
#define UNIXNU_AUTH_ANISETTE_URL_PATH    "/private/var/db/unixnu-auth/anisette_url.txt"
#define UNIXNU_AUTH_DEFAULT_ANISETTE_URL "http://127.0.0.1:6969"
#define UNIXNU_AUTH_CDPD_GUARD_PATH      "/private/var/db/unixnu-auth/cdpd_guard.txt"
#define UNIXNU_AUTH_APNS_TOKEN_PATH      "/private/var/db/unixnu-auth/apns_token.txt"
#define UNIXNU_AUTH_APNS_P12_PRIMARY     "/private/var/db/unixnu-auth/apns_identity.p12"
#define UNIXNU_AUTH_APNS_P12_FALLBACK    "/private/var/mobile/Library/ApplePushService/apns_identity.p12"
#define UNIXNU_AUTH_APNS_PASS_PRIMARY    "/private/var/db/unixnu-auth/apns_identity.pass"
#define UNIXNU_AUTH_APNS_PASS_FALLBACK   "/private/var/mobile/Library/ApplePushService/apns_identity.pass"
#define UNIXNU_AUTH_APNS_P12_MIN_BYTES   256u
#define UNIXNU_AUTH_APNS_P12_MAX_BYTES   (64u * 1024u)
#define UNIXNU_AUTH_APNS_PASS_MAX_BYTES  256u
#define UNIXNU_AUTH_APNS_TOKEN_MIN_HEX   64u
#define UNIXNU_AUTH_APNS_TOKEN_MAX_HEX   128u
#define UNIXNU_AUTH_RETRY_TTL_MS         5000LL
#define UNIXNU_AUTH_ANISETTE_TTL_MS      2000LL
#define UNIXNU_LEGACY_SYNTH_PERSONA      "11111111-1111-4111-8111-000000000501"
#define UNIXNU_PERSONAL_PERSONA_FALLBACK "FEEDEEEE-DDDD-CCCC-BBBB-0000000001F5"

#define DYLD_INTERPOSE(_replacement, _replacee)                                           \
    __attribute__((used)) static struct {                                                 \
        const void *replacement;                                                          \
        const void *replacee;                                                             \
    } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = {           \
        (const void *)(uintptr_t)&_replacement,                                           \
        (const void *)(uintptr_t)&_replacee,                                              \
    }

static char g_proc[64] = "";
static bool g_disabled = false;
static bool g_is_akd = false;
static bool g_is_apsd = false;
static bool g_is_cdpd = false;
static bool g_is_cloudd = false;
static bool g_is_icloud_auth_client = false;
static bool g_needs_kc_compat = false;
static bool g_verbose = false;

static int64_t
unixnu_monotonic_ms(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0LL;
    }
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
}

static void
unixnu_log(const char *fmt, ...)
{
    if (!g_verbose) {
        return;
    }
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
}

static int
unixnu_open_retry(const char *path, int flags)
{
    int fd;
    do {
        fd = open(path, flags, 0);
    } while (fd < 0 && errno == EINTR);
    return fd;
}

static bool
unixnu_check_disable_sentinel(void)
{
    struct stat st;
    return lstat(UNIXNU_AUTH_DISABLE_PATH, &st) == 0;
}

static bool
unixnu_swizzle_method(const char *cls_name, const char *sel_name, bool is_class_method,
                      IMP replacement, IMP *orig_out)
{
    Class cls = objc_getClass(cls_name);
    if (cls == Nil) {
        return false;
    }
    SEL sel = sel_registerName(sel_name);
    Method m = is_class_method ? class_getClassMethod(cls, sel) : class_getInstanceMethod(cls, sel);
    if (m == NULL) {
        return false;
    }
    IMP cur = method_getImplementation(m);
    if (cur == replacement) {
        return true;
    }
    IMP prev = method_setImplementation(m, replacement);
    if (orig_out != NULL) {
        __atomic_store_n(orig_out, prev, __ATOMIC_RELEASE);
    }
    return prev != NULL;
}

static void
unixnu_dict_set_ci(NSMutableDictionary *dict, NSString *key, id value)
{
    if (dict == nil || key == nil || value == nil) {
        return;
    }
    NSMutableArray *toRemove = nil;
    for (id existing in dict) {
        if ([existing isKindOfClass:[NSString class]] &&
            [(NSString *)existing caseInsensitiveCompare:key] == NSOrderedSame &&
            ![(NSString *)existing isEqualToString:key]) {
            if (toRemove == nil) {
                toRemove = [NSMutableArray arrayWithCapacity:2];
            }
            [toRemove addObject:existing];
        }
    }
    if (toRemove != nil) {
        [dict removeObjectsForKeys:toRemove];
    }
    dict[key] = value;
}

/* ============================================================================
 * Module 1: Non-SEP Keychain Protection-Class Mapping (akpu/SecAccessControl -> cku)
 * ============================================================================ */

static _Thread_local int t_in_sec_item = 0;

static CFDictionaryRef
unixnu_adjust_kc_dict(CFDictionaryRef dict)
{
    if (dict == NULL || CFGetTypeID(dict) != CFDictionaryGetTypeID()) {
        return NULL;
    }
    CFTypeRef ac = CFDictionaryGetValue(dict, kSecAttrAccessControl);
    CFTypeRef acc = CFDictionaryGetValue(dict, kSecAttrAccessible);
    if (ac != NULL) {
        CFMutableDictionaryRef copy = CFDictionaryCreateMutableCopy(NULL, 0, dict);
        if (copy != NULL) {
            CFDictionaryRemoveValue(copy, kSecAttrAccessControl);
            CFDictionarySetValue(copy, kSecAttrAccessible, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly);
        }
        return copy;
    }
    if (acc != NULL && CFGetTypeID(acc) == CFStringGetTypeID() &&
        CFEqual(acc, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly)) {
        CFMutableDictionaryRef copy = CFDictionaryCreateMutableCopy(NULL, 0, dict);
        if (copy != NULL) {
            CFDictionarySetValue(copy, kSecAttrAccessible, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly);
        }
        return copy;
    }
    return NULL;
}

static OSStatus
unixnu_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result)
{
    if (g_disabled || !g_needs_kc_compat || t_in_sec_item > 0) {
        return SecItemAdd(attributes, result);
    }
    t_in_sec_item++;
    CFDictionaryRef adj = unixnu_adjust_kc_dict(attributes);
    OSStatus st = SecItemAdd(adj != NULL ? adj : attributes, result);
    if (adj != NULL) {
        CFRelease(adj);
    }
    t_in_sec_item--;
    return st;
}

static OSStatus
unixnu_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate)
{
    if (g_disabled || !g_needs_kc_compat || t_in_sec_item > 0) {
        return SecItemUpdate(query, attributesToUpdate);
    }
    t_in_sec_item++;
    CFDictionaryRef adj = unixnu_adjust_kc_dict(attributesToUpdate);
    OSStatus st = SecItemUpdate(query, adj != NULL ? adj : attributesToUpdate);
    if (adj != NULL) {
        CFRelease(adj);
    }
    t_in_sec_item--;
    return st;
}

DYLD_INTERPOSE(unixnu_SecItemAdd, SecItemAdd);
DYLD_INTERPOSE(unixnu_SecItemUpdate, SecItemUpdate);

/* ============================================================================
 * Module 2 & 3: Default-On Loopback Anisette-v3 Relay, GSA 4-tuple, BAA
 *               Exemption, Strict HTTPS *.icloud.com Header Alignment,
 *               AppleAccount Absinthe Skip & APNs Token Helper
 * ============================================================================ */

static pthread_mutex_t g_ani_mu = PTHREAD_MUTEX_INITIALIZER;
static char g_ani_url_cached[256] = "";
static int64_t g_ani_url_checked_ms = 0LL;
static NSDictionary *g_ani_hdrs_cached = nil;
static int64_t g_ani_hdrs_cached_ms = 0LL;

static bool
unixnu_read_anisette_url(char *out, size_t cap)
{
    if (g_disabled) {
        return false;
    }
    int64_t now = unixnu_monotonic_ms();
    pthread_mutex_lock(&g_ani_mu);
    if (g_ani_url_checked_ms != 0LL && (now - g_ani_url_checked_ms) < UNIXNU_AUTH_RETRY_TTL_MS) {
        bool ok = (g_ani_url_cached[0] != '\0');
        if (ok && out != NULL && cap > 0u) {
            strlcpy(out, g_ani_url_cached, cap);
        }
        pthread_mutex_unlock(&g_ani_mu);
        return ok;
    }
    pthread_mutex_unlock(&g_ani_mu);

    char url_buf[256];
    url_buf[0] = '\0';

    if (!unixnu_check_disable_sentinel()) {
        int fd = unixnu_open_retry(UNIXNU_AUTH_ANISETTE_URL_PATH, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (fd >= 0) {
            struct stat st;
            if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size < 512) {
                char raw[512];
                ssize_t n = read(fd, raw, sizeof(raw) - 1u);
                if (n > 0) {
                    raw[n] = '\0';
                    /* If file explicitly says "off", rw_anisette_sanitize_url returns false -> disabled. */
                    (void)rw_anisette_sanitize_url(raw, url_buf, sizeof(url_buf));
                }
            }
            close(fd);
        } else if (errno == ENOENT) {
            /* Default ON: loopback unixnu-anisetted on 127.0.0.1:6969 with zero pre-created files. */
            strlcpy(url_buf, UNIXNU_AUTH_DEFAULT_ANISETTE_URL, sizeof(url_buf));
        }
    }

    pthread_mutex_lock(&g_ani_mu);
    strlcpy(g_ani_url_cached, url_buf, sizeof(g_ani_url_cached));
    g_ani_url_checked_ms = now;
    bool ok = (g_ani_url_cached[0] != '\0');
    if (ok && out != NULL && cap > 0u) {
        strlcpy(out, g_ani_url_cached, cap);
    }
    pthread_mutex_unlock(&g_ani_mu);
    return ok;
}

static bool
unixnu_is_gsa_url(NSURL *url)
{
    if (url == nil) {
        return false;
    }
    NSString *scheme = url.scheme.lowercaseString;
    NSString *host = url.host.lowercaseString;
    if (![scheme isEqualToString:@"https"] || host == nil) {
        return false;
    }
    return [host isEqualToString:@"gsa.apple.com"] ||
           [host isEqualToString:@"gsas.apple.com"] ||
           [host isEqualToString:@"idmsa.apple.com"] ||
           [host isEqualToString:@"appleid.apple.com"] ||
           [host isEqualToString:@"iforgot.apple.com"] ||
           [host isEqualToString:@"auth.apple.com"] ||
           [host isEqualToString:@"developerservices2.apple.com"] ||
           [host isEqualToString:@"appstoreconnect.apple.com"] ||
           [host hasSuffix:@".gsa.apple.com"] ||
           [host hasSuffix:@".idmsa.apple.com"];
}

static bool
unixnu_is_icloud_https_url(NSURL *url)
{
    if (url == nil) {
        return false;
    }
    NSString *scheme = url.scheme.lowercaseString;
    NSString *host = url.host.lowercaseString;
    if (![scheme isEqualToString:@"https"] || host == nil) {
        return false;
    }
    return [host isEqualToString:@"icloud.com"] || [host hasSuffix:@".icloud.com"];
}

static bool
unixnu_is_icloud_content_url(NSURL *url)
{
    if (url == nil) {
        return false;
    }
    NSString *host = url.host.lowercaseString;
    if (host == nil) {
        return false;
    }
    return [host isEqualToString:@"icloud-content.com"] || [host hasSuffix:@".icloud-content.com"];
}

static NSDictionary *
unixnu_loopback_anisette_get(const char *override_path, bool bypass_cache)
{
    char url_str[256];
    if (!unixnu_read_anisette_url(url_str, sizeof(url_str))) {
        return nil;
    }
    int64_t now = unixnu_monotonic_ms();
    if (!bypass_cache && override_path == NULL) {
        pthread_mutex_lock(&g_ani_mu);
        if (g_ani_hdrs_cached != nil && (now - g_ani_hdrs_cached_ms) < UNIXNU_AUTH_ANISETTE_TTL_MS) {
            NSDictionary *copy = g_ani_hdrs_cached;
            pthread_mutex_unlock(&g_ani_mu);
            return copy;
        }
        pthread_mutex_unlock(&g_ani_mu);
    }

    char host[128], path[128];
    uint16_t port = 0;
    if (!rw_anisette_parse_http_endpoint(url_str, host, sizeof(host), &port, path, sizeof(path))) {
        return nil;
    }
    if (!rw_anisette_is_loopback_url(url_str)) {
        return nil;
    }
    const char *req_path = (override_path != NULL && override_path[0] == '/') ? override_path : path;

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        return nil;
    }
    struct timeval tv = { .tv_sec = (override_path != NULL ? 15 : 8), .tv_usec = 0 };
    (void)setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    (void)setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons(port);
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (connect(fd, (struct sockaddr *)&sa, sizeof(sa)) != 0) {
        close(fd);
        return nil;
    }
    char req[384];
    int req_len = snprintf(req, sizeof(req),
                           "GET %s HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nConnection: close\r\n\r\n",
                           req_path, (unsigned)port);
    if (req_len <= 0 || send(fd, req, (size_t)req_len, 0) != req_len) {
        close(fd);
        return nil;
    }

    char resp[8192];
    size_t total = 0u;
    while (total + 1u < sizeof(resp)) {
        ssize_t r = recv(fd, resp + total, sizeof(resp) - 1u - total, 0);
        if (r < 0 && errno == EINTR) {
            continue;
        }
        if (r <= 0) {
            break;
        }
        total += (size_t)r;
    }
    close(fd);
    resp[total] = '\0';

    char *body = strstr(resp, "\r\n\r\n");
    if (body == NULL) {
        return nil;
    }
    body += 4;
    size_t body_len = total - (size_t)(body - resp);
    if (body_len < 2u) {
        return nil;
    }

    NSData *jsonData = [NSData dataWithBytes:body length:body_len];
    id parsed = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSDictionary *dict = (NSDictionary *)parsed;
    if (![dict[@"X-Apple-I-MD-M"] isKindOfClass:[NSString class]] ||
        ![dict[@"X-Apple-I-MD"] isKindOfClass:[NSString class]]) {
        return nil;
    }

    pthread_mutex_lock(&g_ani_mu);
    g_ani_hdrs_cached = [dict copy];
    g_ani_hdrs_cached_ms = now;
    pthread_mutex_unlock(&g_ani_mu);
    return g_ani_hdrs_cached;
}

static NSDictionary *
unixnu_fetch_anisette_headers(void)
{
    return unixnu_loopback_anisette_get(NULL, false);
}

static bool
unixnu_reprovision_anisette(void)
{
    NSDictionary *hdrs = unixnu_loopback_anisette_get("/reprovision", true);
    return hdrs != nil;
}

static id
unixnu_build_ak_anisette_data(NSDictionary *hdrs)
{
    if (hdrs == nil) {
        return nil;
    }
    Class cls = objc_getClass("AKAnisetteData");
    if (cls == Nil) {
        return nil;
    }
    id obj = ((id (*)(id, SEL))objc_msgSend)((id)cls, sel_registerName("alloc"));
    obj = ((id (*)(id, SEL))objc_msgSend)(obj, sel_registerName("init"));
    if (obj == nil) {
        return nil;
    }
    NSString *mid = hdrs[@"X-Apple-I-MD-M"];
    NSString *otp = hdrs[@"X-Apple-I-MD"];
    NSString *rinfoStr = [hdrs[@"X-Apple-I-MD-RINFO"] description];
    uint64_t rinfo = rw_anisette_parse_rinfo(rinfoStr.UTF8String);
    if ([obj respondsToSelector:sel_registerName("setMachineID:")]) {
        ((void (*)(id, SEL, id))objc_msgSend)(obj, sel_registerName("setMachineID:"), mid);
    }
    if ([obj respondsToSelector:sel_registerName("setOneTimePassword:")]) {
        ((void (*)(id, SEL, id))objc_msgSend)(obj, sel_registerName("setOneTimePassword:"), otp);
    }
    if ([obj respondsToSelector:sel_registerName("setRoutingInfo:")]) {
        ((void (*)(id, SEL, uint64_t))objc_msgSend)(obj, sel_registerName("setRoutingInfo:"), rinfo);
    }
    return obj;
}

static void
unixnu_apply_gsa_identity_to_request(NSMutableURLRequest *req, bool include_md)
{
    if (req == nil || ![req isKindOfClass:[NSMutableURLRequest class]]) {
        return;
    }
    NSURL *url = req.URL;
    bool is_gsa = unixnu_is_gsa_url(url);
    bool is_icloud = unixnu_is_icloud_https_url(url);
    if (!is_gsa && !is_icloud) {
        return;
    }
    NSDictionary *hdrs = unixnu_fetch_anisette_headers();
    if (hdrs == nil) {
        return;
    }
    NSString *mid = hdrs[@"X-Apple-I-MD-M"];
    NSString *otp = hdrs[@"X-Apple-I-MD"];
    NSString *lu = hdrs[@"X-Apple-I-MD-LU"];
    NSString *rinfo = [hdrs[@"X-Apple-I-MD-RINFO"] description];
    NSString *gsaClient = hdrs[@"X-UniXNU-GSA-Client-Info"] ?: hdrs[@"X-Redwood-GSA-Client-Info"] ?: hdrs[@"X-MMe-Client-Info"];
    NSString *gsaDevId = hdrs[@"X-UniXNU-GSA-Device-Id"] ?: hdrs[@"X-Redwood-GSA-Device-Id"] ?: hdrs[@"X-Mme-Device-Id"];

    if (include_md) {
        if (mid.length > 0) [req setValue:mid forHTTPHeaderField:@"X-Apple-I-MD-M"];
        if (otp.length > 0) [req setValue:otp forHTTPHeaderField:@"X-Apple-I-MD"];
        if (rinfo.length > 0) [req setValue:rinfo forHTTPHeaderField:@"X-Apple-I-MD-RINFO"];
    }
    if (lu.length > 0) {
        [req setValue:lu forHTTPHeaderField:@"X-Apple-I-MD-LU"];
    }
    NSString *srl = hdrs[@"X-Apple-I-SRL-NO"];
    if ([srl isKindOfClass:[NSString class]] && srl.length >= 10) {
        [req setValue:srl forHTTPHeaderField:@"X-Apple-I-SRL-NO"];
    }
    if (gsaClient.length > 0) {
        [req setValue:gsaClient forHTTPHeaderField:@"X-MMe-Client-Info"];
    }
    if (gsaDevId.length > 0) {
        [req setValue:gsaDevId forHTTPHeaderField:@"X-Mme-Device-Id"];
        [req setValue:gsaDevId forHTTPHeaderField:@"X-Apple-I-Provisioning-Device-Id"];
        if (is_icloud) {
            [req setValue:gsaDevId forHTTPHeaderField:@"Device-UDID"];
            [req setValue:gsaDevId forHTTPHeaderField:@"X-Apple-Device-Id"];
            if (gsaClient.length > 0 && [req valueForHTTPHeaderField:@"X-Apple-Client-Info"] != nil) {
                [req setValue:gsaClient forHTTPHeaderField:@"X-Apple-Client-Info"];
            }
            if ([req valueForHTTPHeaderField:@"X-Client-UDID"] != nil) {
                [req setValue:gsaDevId forHTTPHeaderField:@"X-Client-UDID"];
            }
        }
    }
}

/* --- AKNativeAnisetteService hooks --- */

static void (*orig_nat_fetch_anisette)(id, SEL, BOOL, void (^)(id, NSError *));
static void
hook_nat_fetch_anisette(id self, SEL _cmd, BOOL shouldProvision, void (^completion)(id, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(id, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *hdrs = unixnu_fetch_anisette_headers();
            id data = unixnu_build_ak_anisette_data(hdrs);
            if (data != nil) {
                cb(data, nil);
                return;
            }
            void (*fn)(id, SEL, BOOL, void (^)(id, NSError *)) =
                __atomic_load_n(&orig_nat_fetch_anisette, __ATOMIC_ACQUIRE);
            if (fn != NULL) {
                fn(self, _cmd, shouldProvision, cb);
            } else {
                cb(nil, nil);
            }
        });
        return;
    }
    void (*fn)(id, SEL, BOOL, void (^)(id, NSError *)) =
        __atomic_load_n(&orig_nat_fetch_anisette, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, shouldProvision, completion);
    }
}

static void (*orig_nat_prov)(id, SEL, void (^)(BOOL, NSError *));
static void
hook_nat_prov(id self, SEL _cmd, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(BOOL, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            bool ok = (unixnu_fetch_anisette_headers() != nil);
            cb(ok ? YES : NO, nil);
        });
        return;
    }
    void (*fn)(id, SEL, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_nat_prov, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, completion);
    }
}

static void (*orig_nat_sync)(id, SEL, id, void (^)(BOOL, NSError *));
static void
hook_nat_sync(id self, SEL _cmd, id simData, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        /* Never call /reprovision during sync: rotating MID mid-login invalidates SRP/PET. */
        void (^cb)(BOOL, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cb(YES, nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_nat_sync, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, simData, completion);
    }
}

static void (*orig_nat_erase)(id, SEL, void (^)(BOOL, NSError *));
static void
hook_nat_erase(id self, SEL _cmd, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(BOOL, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            (void)unixnu_reprovision_anisette();
            cb(YES, nil);
        });
        return;
    }
    void (*fn)(id, SEL, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_nat_erase, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, completion);
    }
}

static BOOL (*orig_nat_vm_baa_exempt)(id, SEL);
static BOOL
hook_nat_vm_baa_exempt(id self, SEL _cmd)
{
    char url[256];
    if (unixnu_read_anisette_url(url, sizeof(url))) {
        return YES;
    }
    BOOL (*fn)(id, SEL) = __atomic_load_n(&orig_nat_vm_baa_exempt, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : NO;
}

/* --- BAA Exemption (AKDevice + AKStrongDeviceIdentitySigner) --- */

static BOOL (*orig_ak_device_strong_id)(id, SEL);
static BOOL
hook_ak_device_strong_id(id self, SEL _cmd)
{
    char url[256];
    if (unixnu_read_anisette_url(url, sizeof(url))) {
        return NO;
    }
    BOOL (*fn)(id, SEL) = __atomic_load_n(&orig_ak_device_strong_id, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : NO;
}

static void (*orig_ak_should_exclude_baa)(id, SEL, id, id, void (^)(BOOL, NSError *));
static void
hook_ak_should_exclude_baa(id self, SEL _cmd, id procName, id hostName, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (unixnu_read_anisette_url(url, sizeof(url))) {
        if (completion != nil) {
            void (^cb)(BOOL, NSError *) = [completion copy];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                cb(YES, nil);
            });
        }
        return;
    }
    void (*fn)(id, SEL, id, id, void (^)(BOOL, NSError *)) =
        __atomic_load_n(&orig_ak_should_exclude_baa, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, procName, hostName, completion);
    }
}

/* --- AKAnisetteProvisioningService XPC delegate hooks (inside akd) --- */

static void (*orig_svc_fetch)(id, SEL, id, BOOL, void (^)(id, NSError *));
static void
hook_svc_fetch(id self, SEL _cmd, id ctx, BOOL prov, void (^completion)(id, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(id, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            id data = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
            if (data != nil) {
                cb(data, nil);
                return;
            }
            void (*fn)(id, SEL, id, BOOL, void (^)(id, NSError *)) =
                __atomic_load_n(&orig_svc_fetch, __ATOMIC_ACQUIRE);
            if (fn != NULL) {
                fn(self, _cmd, ctx, prov, cb);
            } else {
                cb(nil, nil);
            }
        });
        return;
    }
    void (*fn)(id, SEL, id, BOOL, void (^)(id, NSError *)) = __atomic_load_n(&orig_svc_fetch, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, ctx, prov, completion);
    }
}

static void (*orig_svc_fetch_dev)(id, SEL, BOOL, id, void (^)(id, NSError *));
static void
hook_svc_fetch_dev(id self, SEL _cmd, BOOL prov, id device, void (^completion)(id, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(id, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            id data = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
            if (data != nil) {
                cb(data, nil);
                return;
            }
            void (*fn)(id, SEL, BOOL, id, void (^)(id, NSError *)) =
                __atomic_load_n(&orig_svc_fetch_dev, __ATOMIC_ACQUIRE);
            if (fn != NULL) {
                fn(self, _cmd, prov, device, cb);
            } else {
                cb(nil, nil);
            }
        });
        return;
    }
    void (*fn)(id, SEL, BOOL, id, void (^)(id, NSError *)) =
        __atomic_load_n(&orig_svc_fetch_dev, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, prov, device, completion);
    }
}

static void (*orig_svc_prov_ctx)(id, SEL, id, void (^)(BOOL, NSError *));
static void
hook_svc_prov_ctx(id self, SEL _cmd, id ctx, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(BOOL, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cb(unixnu_fetch_anisette_headers() != nil ? YES : NO, nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_svc_prov_ctx, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, ctx, completion);
    }
}

static void (*orig_svc_prov_dev)(id, SEL, id, void (^)(BOOL, NSError *));
static void
hook_svc_prov_dev(id self, SEL _cmd, id dev, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(BOOL, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cb(unixnu_fetch_anisette_headers() != nil ? YES : NO, nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_svc_prov_dev, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, dev, completion);
    }
}

static void (*orig_svc_sync_ctx)(id, SEL, id, id, void (^)(BOOL, NSError *));
static void
hook_svc_sync_ctx(id self, SEL _cmd, id ctx, id simData, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(BOOL, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cb(YES, nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, id, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_svc_sync_ctx, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, ctx, simData, completion);
    }
}

static void (*orig_svc_sync_dev)(id, SEL, id, id, void (^)(BOOL, NSError *));
static void
hook_svc_sync_dev(id self, SEL _cmd, id simData, id dev, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(BOOL, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cb(YES, nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, id, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_svc_sync_dev, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, simData, dev, completion);
    }
}

static void (*orig_svc_erase_dev)(id, SEL, id, void (^)(BOOL, NSError *));
static void
hook_svc_erase_dev(id self, SEL _cmd, id dev, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(BOOL, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            (void)unixnu_reprovision_anisette();
            cb(YES, nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_svc_erase_dev, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, dev, completion);
    }
}

static void (*orig_svc_reset_id)(id, SEL, void (^)(BOOL, NSError *));
static void
hook_svc_reset_id(id self, SEL _cmd, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(BOOL, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            (void)unixnu_reprovision_anisette();
            cb(YES, nil);
        });
        return;
    }
    void (*fn)(id, SEL, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_svc_reset_id, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, completion);
    }
}

static void (*orig_svc_set_time_adj)(id, SEL, id, void (^)(uint64_t, NSError *));
static void
hook_svc_set_time_adj(id self, SEL _cmd, id serverTime, void (^completion)(uint64_t, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(uint64_t, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cb(0ULL, nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, void (^)(uint64_t, NSError *)) =
        __atomic_load_n(&orig_svc_set_time_adj, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, serverTime, completion);
    }
}

static void (*orig_svc_refresh_baa)(id, SEL, void (^)(BOOL, NSError *));
static void
hook_svc_refresh_baa(id self, SEL _cmd, void (^completion)(BOOL, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(BOOL, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cb(YES, nil);
        });
        return;
    }
    void (*fn)(id, SEL, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_svc_refresh_baa, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, completion);
    }
}

/* --- AKAnisetteProvisioningController client hooks --- */

static id (*orig_apc_data_err)(id, SEL, NSError *__autoreleasing *);
static id
hook_apc_data_err(id self, SEL _cmd, NSError *__autoreleasing *error)
{
    char url[256];
    if (unixnu_read_anisette_url(url, sizeof(url))) {
        id data = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
        if (data != nil) {
            if (error != NULL) *error = nil;
            return data;
        }
    }
    id (*fn)(id, SEL, NSError *__autoreleasing *) = __atomic_load_n(&orig_apc_data_err, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd, error) : nil;
}

static void (*orig_apc_data_comp)(id, SEL, void (^)(id, NSError *));
static void
hook_apc_data_comp(id self, SEL _cmd, void (^completion)(id, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(id, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            id data = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
            if (data != nil) {
                cb(data, nil);
                return;
            }
            void (*fn)(id, SEL, void (^)(id, NSError *)) = __atomic_load_n(&orig_apc_data_comp, __ATOMIC_ACQUIRE);
            if (fn != NULL) fn(self, _cmd, cb);
            else cb(nil, nil);
        });
        return;
    }
    void (*fn)(id, SEL, void (^)(id, NSError *)) = __atomic_load_n(&orig_apc_data_comp, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, completion);
}

static id (*orig_apc_req_err)(id, SEL, id, NSError *__autoreleasing *);
static id
hook_apc_req_err(id self, SEL _cmd, id req, NSError *__autoreleasing *error)
{
    char url[256];
    if (unixnu_read_anisette_url(url, sizeof(url))) {
        id data = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
        if (data != nil) {
            if (error != NULL) *error = nil;
            return data;
        }
    }
    id (*fn)(id, SEL, id, NSError *__autoreleasing *) = __atomic_load_n(&orig_apc_req_err, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd, req, error) : nil;
}

static void (*orig_apc_req_comp)(id, SEL, id, void (^)(id, NSError *));
static void
hook_apc_req_comp(id self, SEL _cmd, id req, void (^completion)(id, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(id, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            id data = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
            if (data != nil) {
                cb(data, nil);
                return;
            }
            void (*fn)(id, SEL, id, void (^)(id, NSError *)) = __atomic_load_n(&orig_apc_req_comp, __ATOMIC_ACQUIRE);
            if (fn != NULL) fn(self, _cmd, req, cb);
            else cb(nil, nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, void (^)(id, NSError *)) = __atomic_load_n(&orig_apc_req_comp, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, req, completion);
}

static id (*orig_apc_fetch_err)(id, SEL, BOOL, NSError *__autoreleasing *);
static id
hook_apc_fetch_err(id self, SEL _cmd, BOOL prov, NSError *__autoreleasing *error)
{
    char url[256];
    if (unixnu_read_anisette_url(url, sizeof(url))) {
        id data = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
        if (data != nil) {
            if (error != NULL) *error = nil;
            return data;
        }
    }
    id (*fn)(id, SEL, BOOL, NSError *__autoreleasing *) = __atomic_load_n(&orig_apc_fetch_err, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd, prov, error) : nil;
}

static void (*orig_apc_fetch_comp)(id, SEL, BOOL, void (^)(id, NSError *));
static void
hook_apc_fetch_comp(id self, SEL _cmd, BOOL prov, void (^completion)(id, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(id, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            id data = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
            if (data != nil) {
                cb(data, nil);
                return;
            }
            void (*fn)(id, SEL, BOOL, void (^)(id, NSError *)) =
                __atomic_load_n(&orig_apc_fetch_comp, __ATOMIC_ACQUIRE);
            if (fn != NULL) fn(self, _cmd, prov, cb);
            else cb(nil, nil);
        });
        return;
    }
    void (*fn)(id, SEL, BOOL, void (^)(id, NSError *)) = __atomic_load_n(&orig_apc_fetch_comp, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, prov, completion);
}

static void (*orig_apc_set_time_adj)(id, SEL, id, void (^)(NSError *));
static void
hook_apc_set_time_adj(id self, SEL _cmd, id serverTime, void (^completion)(NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cb(nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, void (^)(NSError *)) = __atomic_load_n(&orig_apc_set_time_adj, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, serverTime, completion);
}

/* --- AKAppleIDPushHelperService (akd APNs fast-nil, cmd=100 guard, optional token file) --- */

static NSData *(*orig_ak_public_aps_token)(id, SEL);
static _Thread_local int t_in_ak_aps_probe = 0;

static NSData *
hook_ak_public_aps_token(id self, SEL _cmd)
{
    NSData *(*fn)(id, SEL) = __atomic_load_n(&orig_ak_public_aps_token, __ATOMIC_ACQUIRE);
    if (g_disabled || t_in_ak_aps_probe > 0 || self == nil) {
        return fn != NULL ? fn(self, _cmd) : nil;
    }
    Class cls = object_getClass(self);
    Ivar q_ivar = cls != Nil ? class_getInstanceVariable(cls, "_pushServiceQueue") : NULL;
    Ivar conn_ivar = cls != Nil ? class_getInstanceVariable(cls, "_apsConnection") : NULL;
    if (q_ivar == NULL || conn_ivar == NULL || ivar_getOffset(q_ivar) <= 0 || ivar_getOffset(conn_ivar) <= 0) {
        return fn != NULL ? fn(self, _cmd) : nil;
    }
    id q_obj = object_getIvar(self, q_ivar);
    if (q_obj == nil) {
        return fn != NULL ? fn(self, _cmd) : nil;
    }
    dispatch_queue_t q = (dispatch_queue_t)q_obj;
    __block bool has_conn = false;
    __block bool has_tok = false;
    SEL pub_sel = sel_registerName("publicToken");

    t_in_ak_aps_probe++;
    const char *cur_lbl = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
    const char *q_lbl = dispatch_queue_get_label(q);
    if (cur_lbl != NULL && q_lbl != NULL && q_lbl[0] != '\0' && strcmp(cur_lbl, q_lbl) == 0) {
        id conn = object_getIvar(self, conn_ivar);
        has_conn = (conn != nil);
        if (conn != nil && [conn respondsToSelector:pub_sel]) {
            NSData *tok = ((NSData *(*)(id, SEL))objc_msgSend)(conn, pub_sel);
            has_tok = (tok != nil);
        }
    } else {
        dispatch_sync(q, ^{
            id conn = object_getIvar(self, conn_ivar);
            has_conn = (conn != nil);
            if (conn != nil && [conn respondsToSelector:pub_sel]) {
                NSData *tok = ((NSData *(*)(id, SEL))objc_msgSend)(conn, pub_sel);
                has_tok = (tok != nil);
            }
        });
    }
    t_in_ak_aps_probe--;

    if (has_conn && !has_tok) {
        unixnu_log("unixnu_ios_auth[akd]: _publicAPSToken fast-nil (skip 30s wait while apsd connects)\n");
        return nil;
    }
    return fn != NULL ? fn(self, _cmd) : nil;
}

static BOOL (*orig_ak_should_process_push)(id, SEL, id, id);
static BOOL
hook_ak_should_process_push(id self, SEL _cmd, id message, id account)
{
    if (g_is_akd && !g_disabled && message != nil) {
        SEL cmd_sel = sel_registerName("command");
        if ([message respondsToSelector:cmd_sel]) {
            NSUInteger cmd = ((NSUInteger (*)(id, SEL))objc_msgSend)(message, cmd_sel);
            /* Allow command 100 (AKPushMessageCommandShowLoginCode) by default since
             * +[AKAppleIDCodeGenerator generateLoginCode:] is hooked to redwood_anisetted /login_code.
             * Only suppress if explicit opt-out marker exists. */
            if (cmd == 100u) {
                if (access("/tmp/unixnu_suppress_2fa_push", F_OK) == 0) {
                    unixnu_log("unixnu_ios_auth[akd]: suppress 2FA login-code push cmd=100 (opt-out)\n");
                    return NO;
                }
                unixnu_log("unixnu_ios_auth[akd]: allow 2FA login-code push cmd=100\n");
            }
        }
    }
    BOOL (*fn)(id, SEL, id, id) = __atomic_load_n(&orig_ak_should_process_push, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd, message, account) : NO;
}

static pthread_mutex_t g_apns_tok_mu = PTHREAD_MUTEX_INITIALIZER;
static int64_t g_apns_tok_checked_ms = 0LL;
static char g_apns_tok_cached[UNIXNU_AUTH_APNS_TOKEN_MAX_HEX + 1u] = "";

static bool
unixnu_parse_hex_token(const char *raw, char *out, size_t cap)
{
    if (out != NULL && cap > 0u) out[0] = '\0';
    if (raw == NULL || out == NULL || cap <= UNIXNU_AUTH_APNS_TOKEN_MAX_HEX) return false;
    while (*raw == ' ' || *raw == '\t' || *raw == '\r' || *raw == '\n') raw++;
    size_t len = 0u;
    while (raw[len] != '\0' && raw[len] != '\r' && raw[len] != '\n' && raw[len] != ' ' && raw[len] != '\t') {
        char c = raw[len];
        bool is_hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if (!is_hex || len >= UNIXNU_AUTH_APNS_TOKEN_MAX_HEX) {
            return false;
        }
        out[len++] = c;
    }
    if (len < UNIXNU_AUTH_APNS_TOKEN_MIN_HEX || (len & 1u) != 0u) {
        out[0] = '\0';
        return false;
    }
    out[len] = '\0';
    return true;
}

static bool
unixnu_read_apns_token_file(char *out, size_t cap)
{
    int64_t now = unixnu_monotonic_ms();
    pthread_mutex_lock(&g_apns_tok_mu);
    if (g_apns_tok_checked_ms != 0LL && (now - g_apns_tok_checked_ms) < UNIXNU_AUTH_RETRY_TTL_MS) {
        bool ok = (g_apns_tok_cached[0] != '\0');
        if (ok && out != NULL && cap > 0u) strlcpy(out, g_apns_tok_cached, cap);
        pthread_mutex_unlock(&g_apns_tok_mu);
        return ok;
    }
    pthread_mutex_unlock(&g_apns_tok_mu);

    char tok[UNIXNU_AUTH_APNS_TOKEN_MAX_HEX + 1u];
    tok[0] = '\0';
    int fd = unixnu_open_retry(UNIXNU_AUTH_APNS_TOKEN_PATH, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd >= 0) {
        struct stat st;
        if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size >= (off_t)UNIXNU_AUTH_APNS_TOKEN_MIN_HEX &&
            st.st_size <= 256) {
            char raw[257];
            ssize_t n = read(fd, raw, 256);
            if (n > 0) {
                raw[n] = '\0';
                (void)unixnu_parse_hex_token(raw, tok, sizeof(tok));
            }
        }
        close(fd);
    }

    pthread_mutex_lock(&g_apns_tok_mu);
    strlcpy(g_apns_tok_cached, tok, sizeof(g_apns_tok_cached));
    g_apns_tok_checked_ms = now;
    bool ok = (g_apns_tok_cached[0] != '\0');
    if (ok && out != NULL && cap > 0u) strlcpy(out, g_apns_tok_cached, cap);
    pthread_mutex_unlock(&g_apns_tok_mu);
    return ok;
}

static NSString *(*orig_ak_public_aps_token_string)(id, SEL);
static NSString *
hook_ak_public_aps_token_string(id self, SEL _cmd)
{
    if (!g_disabled) {
        char tok[UNIXNU_AUTH_APNS_TOKEN_MAX_HEX + 1u];
        if (unixnu_read_apns_token_file(tok, sizeof(tok))) {
            NSString *nsTok = [NSString stringWithUTF8String:tok];
            if (nsTok.length >= UNIXNU_AUTH_APNS_TOKEN_MIN_HEX) {
                return nsTok;
            }
        }
    }
    NSString *(*fn)(id, SEL) = __atomic_load_n(&orig_ak_public_aps_token_string, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : nil;
}

/* --- AIASSession GSA 4-tuple & Request.cpd alignment (akd only) --- */

static id (*orig_aias_req_with_url)(id, SEL, id, id, id, id, id, id, id, id);
static _Thread_local int t_in_aias_hook = 0;

static id
hook_aias_request_with_url(id self, SEL _cmd, id url, id data, id clientInfo,
                           id proxiedClientInfo, id companionClientInfo,
                           id teamId, id clientId, id additionalHeaders)
{
    id (*fn)(id, SEL, id, id, id, id, id, id, id, id) =
        __atomic_load_n(&orig_aias_req_with_url, __ATOMIC_ACQUIRE);
    id effData = data;
    id effClientInfo = clientInfo;
    id effAddHdrs = additionalHeaders;

    if (t_in_aias_hook == 0 && g_is_akd && !g_disabled &&
        [url isKindOfClass:[NSURL class]] && unixnu_is_gsa_url((NSURL *)url)) {
        t_in_aias_hook++;
        NSDictionary *hdrs = unixnu_fetch_anisette_headers();
        NSString *gsaCi = hdrs[@"X-UniXNU-GSA-Client-Info"] ?: hdrs[@"X-Redwood-GSA-Client-Info"] ?: hdrs[@"X-MMe-Client-Info"];
        NSString *gsaDevId = hdrs[@"X-UniXNU-GSA-Device-Id"] ?: hdrs[@"X-Redwood-GSA-Device-Id"] ?: hdrs[@"X-Mme-Device-Id"];
        if ([gsaCi isKindOfClass:[NSString class]] && gsaCi.length > 0 &&
            [gsaDevId isKindOfClass:[NSString class]] && gsaDevId.length > 0) {
            effClientInfo = gsaCi;
            NSMutableDictionary *mHdrs = [additionalHeaders isKindOfClass:[NSDictionary class]]
                ? [(NSDictionary *)additionalHeaders mutableCopy]
                : [NSMutableDictionary dictionaryWithCapacity:8];
            unixnu_dict_set_ci(mHdrs, @"X-MMe-Client-Info", gsaCi);
            unixnu_dict_set_ci(mHdrs, @"X-Mme-Device-Id", gsaDevId);
            if (mHdrs[@"X-Apple-I-Provisioning-Device-Id"] != nil) {
                unixnu_dict_set_ci(mHdrs, @"X-Apple-I-Provisioning-Device-Id", gsaDevId);
            }
            static NSString *const kAniKeys[] = {
                @"X-Apple-I-MD", @"X-Apple-I-MD-M", @"X-Apple-I-MD-RINFO", @"X-Apple-I-MD-LU",
            };
            for (size_t i = 0; i < sizeof(kAniKeys) / sizeof(kAniKeys[0]); i++) {
                id v = hdrs[kAniKeys[i]];
                if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) {
                    unixnu_dict_set_ci(mHdrs, kAniKeys[i], v);
                }
            }
            effAddHdrs = [mHdrs copy];

            if ([data isKindOfClass:[NSDictionary class]]) {
                NSDictionary *dataDict = (NSDictionary *)data;
                id cpdObj = dataDict[@"cpd"];
                if ([cpdObj isKindOfClass:[NSDictionary class]]) {
                    NSMutableDictionary *mData = [dataDict mutableCopy];
                    NSMutableDictionary *mCpd = [(NSDictionary *)cpdObj mutableCopy];
                    unixnu_dict_set_ci(mCpd, @"X-Mme-Device-Id", gsaDevId);
                    if (mCpd[@"X-MMe-Client-Info"] != nil) {
                        unixnu_dict_set_ci(mCpd, @"X-MMe-Client-Info", gsaCi);
                    }
                    if (mCpd[@"X-Apple-I-Provisioning-Device-Id"] != nil) {
                        unixnu_dict_set_ci(mCpd, @"X-Apple-I-Provisioning-Device-Id", gsaDevId);
                    }
                    for (size_t i = 0; i < sizeof(kAniKeys) / sizeof(kAniKeys[0]); i++) {
                        NSString *k = kAniKeys[i];
                        id v = hdrs[k];
                        if (![v isKindOfClass:[NSString class]] || [(NSString *)v length] == 0) {
                            continue;
                        }
                        if ([k isEqualToString:@"X-Apple-I-MD-RINFO"] && [mCpd[k] isKindOfClass:[NSNumber class]]) {
                            uint64_t rv = rw_anisette_parse_rinfo([(NSString *)v UTF8String]);
                            unixnu_dict_set_ci(mCpd, k, @(rv));
                        } else {
                            unixnu_dict_set_ci(mCpd, k, v);
                        }
                    }
                    mData[@"cpd"] = [mCpd copy];
                    effData = [mData copy];
                }
            }
        }
        t_in_aias_hook--;
    }

    return fn != NULL
        ? fn(self, _cmd, url, effData, effClientInfo, proxiedClientInfo,
             companionClientInfo, teamId, clientId, effAddHdrs)
        : nil;
}

/* --- AuthKit & AppleAccount Request Alignment --- */

static void (*orig_ak_sign_request)(id, SEL, NSMutableURLRequest *);
static void
hook_ak_sign_request(id self, SEL _cmd, NSMutableURLRequest *req)
{
    void (*fn)(id, SEL, NSMutableURLRequest *) = __atomic_load_n(&orig_ak_sign_request, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, req);
    }
    unixnu_apply_gsa_identity_to_request(req, true);
}

static void (*orig_ak_add_ani_hdrs)(id, SEL);
static void
hook_ak_add_ani_hdrs(id self, SEL _cmd)
{
    void (*fn)(id, SEL) = __atomic_load_n(&orig_ak_add_ani_hdrs, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd);
    if ([self isKindOfClass:[NSMutableURLRequest class]]) {
        unixnu_apply_gsa_identity_to_request((NSMutableURLRequest *)self, true);
    }
}

static void (*orig_ak_add_client_info_hdr)(id, SEL);
static void
hook_ak_add_client_info_hdr(id self, SEL _cmd)
{
    void (*fn)(id, SEL) = __atomic_load_n(&orig_ak_add_client_info_hdr, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd);
    if ([self isKindOfClass:[NSMutableURLRequest class]]) {
        unixnu_apply_gsa_identity_to_request((NSMutableURLRequest *)self, false);
    }
}

static void (*orig_ak_add_dev_udid_hdr)(id, SEL);
static void
hook_ak_add_dev_udid_hdr(id self, SEL _cmd)
{
    void (*fn)(id, SEL) = __atomic_load_n(&orig_ak_add_dev_udid_hdr, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd);
    if ([self isKindOfClass:[NSMutableURLRequest class]]) {
        unixnu_apply_gsa_identity_to_request((NSMutableURLRequest *)self, false);
    }
}

static void (*orig_ak_add_prov_udid_hdr)(id, SEL);
static void
hook_ak_add_prov_udid_hdr(id self, SEL _cmd)
{
    void (*fn)(id, SEL) = __atomic_load_n(&orig_ak_add_prov_udid_hdr, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd);
    if ([self isKindOfClass:[NSMutableURLRequest class]]) {
        unixnu_apply_gsa_identity_to_request((NSMutableURLRequest *)self, false);
    }
}

static void (*orig_aa_add_devid_hdr)(id, SEL);
static void
hook_aa_add_devid_hdr(id self, SEL _cmd)
{
    void (*fn)(id, SEL) = __atomic_load_n(&orig_aa_add_devid_hdr, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd);
    if ([self isKindOfClass:[NSMutableURLRequest class]]) {
        unixnu_apply_gsa_identity_to_request((NSMutableURLRequest *)self, false);
    }
}

static NSDictionary *(*orig_aa_dev_prov_info)(id, SEL);
static NSDictionary *
hook_aa_dev_prov_info(id self, SEL _cmd)
{
    char url[256];
    if (unixnu_read_anisette_url(url, sizeof(url))) {
        NSDictionary *hdrs = unixnu_fetch_anisette_headers();
        NSString *mid = [hdrs[@"X-Apple-I-MD-M"] isKindOfClass:[NSString class]] ? hdrs[@"X-Apple-I-MD-M"] : nil;
        NSString *otp = [hdrs[@"X-Apple-I-MD"] isKindOfClass:[NSString class]] ? hdrs[@"X-Apple-I-MD"] : nil;
        if (mid.length > 0 && otp.length > 0) {
            return @{ @"mid_data" : mid, @"otp_data" : otp };
        }
    }
    NSDictionary *(*fn)(id, SEL) = __atomic_load_n(&orig_aa_dev_prov_info, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : nil;
}

static void (*orig_aa_absinthe_flow)(id, SEL, id, id, void (^)(NSDictionary *, NSError *));
static void
hook_aa_absinthe_flow(id self, SEL _cmd, id data, id flowID, void (^completion)(NSDictionary *, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(NSDictionary *, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cb(nil, nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, id, void (^)(NSDictionary *, NSError *)) =
        __atomic_load_n(&orig_aa_absinthe_flow, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, data, flowID, completion);
}

static void (*orig_aa_absinthe_noflow)(id, SEL, id, void (^)(NSDictionary *, NSError *));
static void
hook_aa_absinthe_noflow(id self, SEL _cmd, id data, void (^completion)(NSDictionary *, NSError *))
{
    char url[256];
    if (completion != nil && unixnu_read_anisette_url(url, sizeof(url))) {
        void (^cb)(NSDictionary *, NSError *) = [completion copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cb(nil, nil);
        });
        return;
    }
    void (*fn)(id, SEL, id, void (^)(NSDictionary *, NSError *)) =
        __atomic_load_n(&orig_aa_absinthe_noflow, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, data, completion);
}

static id
unixnu_align_aa_url_request_obj(id reqObj, bool include_aa_md)
{
    if (reqObj == nil || ![reqObj isKindOfClass:[NSURLRequest class]]) {
        return reqObj;
    }
    NSURL *url = ((NSURLRequest *)reqObj).URL;
    if (!unixnu_is_icloud_https_url(url)) {
        return reqObj;
    }
    NSMutableURLRequest *mreq = [reqObj isKindOfClass:[NSMutableURLRequest class]]
        ? (NSMutableURLRequest *)reqObj
        : [(NSURLRequest *)reqObj mutableCopy];
    if (mreq == nil) {
        return reqObj;
    }
    unixnu_apply_gsa_identity_to_request(mreq, false);
    if (include_aa_md) {
        NSDictionary *hdrs = unixnu_fetch_anisette_headers();
        NSString *mid = hdrs[@"X-Apple-I-MD-M"];
        NSString *otp = hdrs[@"X-Apple-I-MD"];
        if ([mid isKindOfClass:[NSString class]] && mid.length > 0 &&
            [otp isKindOfClass:[NSString class]] && otp.length > 0) {
            [mreq setValue:otp forHTTPHeaderField:@"X-Apple-MD"];
            [mreq setValue:mid forHTTPHeaderField:@"X-Apple-MD-M"];
        }
    }
    return mreq;
}


static NSString *(*orig_aa_devinfo_serial)(id, SEL);
static NSString *
hook_aa_devinfo_serial(id self, SEL _cmd)
{
    if (!g_disabled) {
        NSDictionary *hdrs = unixnu_fetch_anisette_headers();
        NSString *srl = hdrs[@"X-Apple-I-SRL-NO"];
        if ([srl isKindOfClass:[NSString class]] && srl.length >= 10) {
            return srl;
        }
    }
    NSString *(*fn)(id, SEL) = __atomic_load_n(&orig_aa_devinfo_serial, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : nil;
}

static NSString *(*orig_ak_dev_serial)(id, SEL);
static NSString *
hook_ak_dev_serial(id self, SEL _cmd)
{
    if (!g_disabled) {
        NSDictionary *hdrs = unixnu_fetch_anisette_headers();
        NSString *srl = hdrs[@"X-Apple-I-SRL-NO"];
        if ([srl isKindOfClass:[NSString class]] && srl.length >= 10) {
            return srl;
        }
    }
    NSString *(*fn)(id, SEL) = __atomic_load_n(&orig_ak_dev_serial, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : nil;
}

static id (*orig_aa_base_req)(id, SEL);
static id
hook_aa_base_req(id self, SEL _cmd)
{
    id (*fn)(id, SEL) = __atomic_load_n(&orig_aa_base_req, __ATOMIC_ACQUIRE);
    id reqObj = fn != NULL ? fn(self, _cmd) : nil;
    return unixnu_align_aa_url_request_obj(reqObj, false);
}

static id (*orig_aa_login_delegates_req)(id, SEL);
static id
hook_aa_login_delegates_req(id self, SEL _cmd)
{
    id (*fn)(id, SEL) = __atomic_load_n(&orig_aa_login_delegates_req, __ATOMIC_ACQUIRE);
    id reqObj = fn != NULL ? fn(self, _cmd) : nil;
    return unixnu_align_aa_url_request_obj(reqObj, true);
}

static id (*orig_aa_login_acct_req)(id, SEL);
static id
hook_aa_login_acct_req(id self, SEL _cmd)
{
    id (*fn)(id, SEL) = __atomic_load_n(&orig_aa_login_acct_req, __ATOMIC_ACQUIRE);
    id reqObj = fn != NULL ? fn(self, _cmd) : nil;
    return unixnu_align_aa_url_request_obj(reqObj, true);
}

static void (*orig_aa_ctx_appleid_hdrs)(id, SEL, id, id, id, void (^)(BOOL, NSDictionary *));
static void
hook_aa_ctx_appleid_hdrs(id self, SEL _cmd, id session, id task, id response,
                         void (^completionHandler)(BOOL, NSDictionary *))
{
    void (*fn)(id, SEL, id, id, id, void (^)(BOOL, NSDictionary *)) =
        __atomic_load_n(&orig_aa_ctx_appleid_hdrs, __ATOMIC_ACQUIRE);
    if (fn == NULL) {
        if (completionHandler != nil) completionHandler(NO, nil);
        return;
    }
    NSURL *taskUrl = nil;
    if (completionHandler != nil && task != nil && !g_disabled) {
        id req = nil;
        if ([task respondsToSelector:@selector(currentRequest)]) {
            req = ((id (*)(id, SEL))objc_msgSend)(task, @selector(currentRequest));
        }
        if (req == nil && [task respondsToSelector:@selector(originalRequest)]) {
            req = ((id (*)(id, SEL))objc_msgSend)(task, @selector(originalRequest));
        }
        if ([req isKindOfClass:[NSURLRequest class]]) {
            taskUrl = ((NSURLRequest *)req).URL;
        }
    }
    if (!unixnu_is_icloud_https_url(taskUrl)) {
        fn(self, _cmd, session, task, response, completionHandler);
        return;
    }
    void (^cb)(BOOL, NSDictionary *) = [completionHandler copy];
    fn(self, _cmd, session, task, response, ^(BOOL shouldRetry, NSDictionary *hdrsIn) {
        if (shouldRetry) {
            NSDictionary *ani = unixnu_fetch_anisette_headers();
            NSString *gsaCi = ani[@"X-UniXNU-GSA-Client-Info"] ?: ani[@"X-Redwood-GSA-Client-Info"] ?: ani[@"X-MMe-Client-Info"];
            NSString *gsaDevId = ani[@"X-UniXNU-GSA-Device-Id"] ?: ani[@"X-Redwood-GSA-Device-Id"] ?: ani[@"X-Mme-Device-Id"];
            NSString *gsaLu = ani[@"X-Apple-I-MD-LU"];
            if ([gsaCi isKindOfClass:[NSString class]] && gsaCi.length > 0 &&
                [gsaDevId isKindOfClass:[NSString class]] && gsaDevId.length > 0) {
                NSMutableDictionary *m = [hdrsIn isKindOfClass:[NSDictionary class]]
                    ? [hdrsIn mutableCopy]
                    : [NSMutableDictionary dictionaryWithCapacity:8];
                unixnu_dict_set_ci(m, @"X-MMe-Client-Info", gsaCi);
                unixnu_dict_set_ci(m, @"X-Mme-Device-Id", gsaDevId);
                unixnu_dict_set_ci(m, @"Device-UDID", gsaDevId);
                unixnu_dict_set_ci(m, @"X-Apple-I-Provisioning-Device-Id", gsaDevId);
                unixnu_dict_set_ci(m, @"X-Apple-Device-Id", gsaDevId);
                if ([gsaLu isKindOfClass:[NSString class]] && gsaLu.length > 0) {
                    unixnu_dict_set_ci(m, @"X-Apple-I-MD-LU", gsaLu);
                }
                NSString *gsaSrl = ani[@"X-Apple-I-SRL-NO"];
                if ([gsaSrl isKindOfClass:[NSString class]] && gsaSrl.length >= 10) {
                    unixnu_dict_set_ci(m, @"X-Apple-I-SRL-NO", gsaSrl);
                }
                cb(shouldRetry, [m copy]);
                return;
            }
        }
        cb(shouldRetry, hdrsIn);
    });
}

/* ============================================================================
 * Upstream Parity Addon (nx789j-hakios-ios26)
 * ============================================================================ */
static _Thread_local int t_in_baa_hook = 0;

static bool
unixnu_baa_has_mid_otp(id obj)
{
    if (obj == nil) return false;
    SEL midSel = sel_registerName("machineID");
    SEL otpSel = sel_registerName("oneTimePassword");
    if (![obj respondsToSelector:midSel] || ![obj respondsToSelector:otpSel]) return false;
    id mid = ((id (*)(id, SEL))objc_msgSend)(obj, midSel);
    id otp = ((id (*)(id, SEL))objc_msgSend)(obj, otpSel);
    return [mid isKindOfClass:[NSString class]] && [(NSString *)mid length] > 0 &&
           [otp isKindOfClass:[NSString class]] && [(NSString *)otp length] > 0;
}

static void
unixnu_baa_fill_from_hdrs(id baa, NSDictionary *hdrs)
{
    if (baa == nil || hdrs == nil) return;
    id midObj = hdrs[@"X-Apple-I-MD-M"];
    id otpObj = hdrs[@"X-Apple-I-MD"];
    if (![midObj isKindOfClass:[NSString class]] || [(NSString *)midObj length] == 0 ||
        ![otpObj isKindOfClass:[NSString class]] || [(NSString *)otpObj length] == 0) return;
    NSString *rinfoStr = [hdrs[@"X-Apple-I-MD-RINFO"] description];
    uint64_t rinfo = rw_anisette_parse_rinfo(rinfoStr.UTF8String);
    SEL setMid = sel_registerName("setMachineID:");
    SEL setOtp = sel_registerName("setOneTimePassword:");
    SEL setRi = sel_registerName("setRoutingInfo:");
    SEL setExcl = sel_registerName("setClientOrHostExcludesBAA:");
    if ([baa respondsToSelector:setMid]) ((void (*)(id, SEL, id))objc_msgSend)(baa, setMid, midObj);
    if ([baa respondsToSelector:setOtp]) ((void (*)(id, SEL, id))objc_msgSend)(baa, setOtp, otpObj);
    if ([baa respondsToSelector:setRi]) ((void (*)(id, SEL, uint64_t))objc_msgSend)(baa, setRi, rinfo);
    if ([baa respondsToSelector:setExcl]) ((void (*)(id, SEL, BOOL))objc_msgSend)(baa, setExcl, YES);
}

static id
unixnu_build_ak_baa_attestation_data(NSDictionary *hdrs)
{
    id akd = unixnu_build_ak_anisette_data(hdrs);
    if (akd == nil) return nil;
    Class cls = objc_getClass("AKBAAAttestationData");
    if (cls == Nil) return nil;
    id allocObj = ((id (*)(id, SEL))objc_msgSend)((id)cls, sel_registerName("alloc"));
    id baa = allocObj != nil ? ((id (*)(id, SEL))objc_msgSend)(allocObj, sel_registerName("init")) : nil;
    if (baa == nil) return nil;
    SEL updSel = sel_registerName("updateFromAnisetteData:");
    if ([baa respondsToSelector:updSel]) ((void (*)(id, SEL, id))objc_msgSend)(baa, updSel, akd);
    else unixnu_baa_fill_from_hdrs(baa, hdrs);
    SEL exclSel = sel_registerName("setClientOrHostExcludesBAA:");
    if ([baa respondsToSelector:exclSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(baa, exclSel, YES);
    return baa;
}

static NSError *
unixnu_anisette_unavailable_error(void)
{
    return [NSError errorWithDomain:@"AKAnisetteError" code:-8004 userInfo:nil];
}

static void (*orig_baa_update_from_anisette)(id, SEL, id);
static void
hook_baa_update_from_anisette(id self, SEL _cmd, id anisetteData)
{
    void (*fn)(id, SEL, id) = __atomic_load_n(&orig_baa_update_from_anisette, __ATOMIC_ACQUIRE);
    char url[256];
    if (t_in_baa_hook > 0 || !unixnu_read_anisette_url(url, sizeof(url))) {
        if (fn != NULL) fn(self, _cmd, anisetteData);
        return;
    }
    t_in_baa_hook++;
    NSDictionary *hdrs = nil;
    id useData = anisetteData;
    if (!unixnu_baa_has_mid_otp(useData)) {
        hdrs = unixnu_fetch_anisette_headers();
        id made = unixnu_build_ak_anisette_data(hdrs);
        if (made != nil) useData = made;
    }
    if (fn != NULL) fn(self, _cmd, useData);
    if (!unixnu_baa_has_mid_otp(self)) {
        if (hdrs == nil) hdrs = unixnu_fetch_anisette_headers();
        unixnu_baa_fill_from_hdrs(self, hdrs);
    }
    SEL exclSel = sel_registerName("setClientOrHostExcludesBAA:");
    if ([self respondsToSelector:exclSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(self, exclSel, YES);
    t_in_baa_hook--;
}

static void (*orig_baa_encode_with_coder)(id, SEL, id);
static void
hook_baa_encode_with_coder(id self, SEL _cmd, id coder)
{
    void (*fn)(id, SEL, id) = __atomic_load_n(&orig_baa_encode_with_coder, __ATOMIC_ACQUIRE);
    char url[256];
    if (t_in_baa_hook == 0 && unixnu_read_anisette_url(url, sizeof(url))) {
        t_in_baa_hook++;
        if (!unixnu_baa_has_mid_otp(self)) {
            NSDictionary *hdrs = unixnu_fetch_anisette_headers();
            if (hdrs != nil) unixnu_baa_fill_from_hdrs(self, hdrs);
        }
        t_in_baa_hook--;
    }
    if (fn != NULL) fn(self, _cmd, coder);
}

static NSDictionary *(*orig_baa_all_headers)(id, SEL);
static NSDictionary *
hook_baa_all_headers(id self, SEL _cmd)
{
    NSDictionary *(*fn)(id, SEL) = __atomic_load_n(&orig_baa_all_headers, __ATOMIC_ACQUIRE);
    char url[256];
    if (t_in_baa_hook > 0 || !unixnu_read_anisette_url(url, sizeof(url))) {
        return fn != NULL ? fn(self, _cmd) : nil;
    }
    t_in_baa_hook++;
    NSDictionary *hdrs = nil;
    if (!unixnu_baa_has_mid_otp(self)) {
        hdrs = unixnu_fetch_anisette_headers();
        unixnu_baa_fill_from_hdrs(self, hdrs);
    }
    NSDictionary *origDict = fn != NULL ? fn(self, _cmd) : nil;
    bool origIsDict = [origDict isKindOfClass:[NSDictionary class]];
    bool origHasMd = origIsDict && [origDict[@"X-Apple-I-MD"] isKindOfClass:[NSString class]] && [(NSString *)origDict[@"X-Apple-I-MD"] length] > 0;
    bool origHasMdm = origIsDict && [origDict[@"X-Apple-I-MD-M"] isKindOfClass:[NSString class]] && [(NSString *)origDict[@"X-Apple-I-MD-M"] length] > 0;
    NSDictionary *result = origDict;
    if (!origIsDict || !origHasMd || !origHasMdm) {
        if (hdrs == nil) hdrs = unixnu_fetch_anisette_headers();
        if ([hdrs isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *pub = origIsDict ? [origDict mutableCopy] : [NSMutableDictionary dictionaryWithCapacity:8];
            static NSString *const kPubKeys[] = {
                @"X-Apple-I-MD", @"X-Apple-I-MD-M", @"X-Apple-I-MD-RINFO",
                @"X-Apple-I-MD-LU", @"X-Apple-I-Client-Time", @"X-Apple-I-TimeZone",
                @"X-Apple-Locale", @"X-Apple-I-SRL-NO"
            };
            for (size_t i = 0; i < sizeof(kPubKeys) / sizeof(kPubKeys[0]); i++) {
                id v = hdrs[kPubKeys[i]];
                if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) pub[kPubKeys[i]] = v;
            }
            result = [pub copy];
        }
    }
    t_in_baa_hook--;
    return result;
}

static void unixnu_dispatch_baa_comp(void (^completion)(id, NSError *)) {
    void (^cb)(id, NSError *) = [completion copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        id baa = unixnu_build_ak_baa_attestation_data(unixnu_fetch_anisette_headers());
        if (baa != nil) cb(baa, nil);
        else cb(nil, unixnu_anisette_unavailable_error());
    });
}
static void unixnu_dispatch_ani_comp(void (^completion)(id, NSError *)) {
    void (^cb)(id, NSError *) = [completion copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        id akd = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
        if (akd != nil) cb(akd, nil);
        else cb(nil, unixnu_anisette_unavailable_error());
    });
}
static void unixnu_dispatch_yes_comp(void (^completion)(BOOL, NSError *), bool reprov) {
    void (^cb)(BOOL, NSError *) = [completion copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (reprov) (void)unixnu_reprovision_anisette();
        cb(YES, nil);
    });
}

#define UNIXNU_DEF_BAA_1(name) \
    static void (*orig_##name)(id, SEL, id, void (^)(id, NSError *)); \
    static void hook_##name(id s, SEL c, id a1, void (^comp)(id, NSError *)) { \
        char u[256]; if (comp != nil && unixnu_read_anisette_url(u, sizeof(u))) { unixnu_dispatch_baa_comp(comp); return; } \
        void (*fn)(id, SEL, id, void (^)(id, NSError *)) = __atomic_load_n(&orig_##name, __ATOMIC_ACQUIRE); \
        if (fn) fn(s, c, a1, comp); \
    }
#define UNIXNU_DEF_BAA_2(name) \
    static void (*orig_##name)(id, SEL, id, id, void (^)(id, NSError *)); \
    static void hook_##name(id s, SEL c, id a1, id a2, void (^comp)(id, NSError *)) { \
        char u[256]; if (comp != nil && unixnu_read_anisette_url(u, sizeof(u))) { unixnu_dispatch_baa_comp(comp); return; } \
        void (*fn)(id, SEL, id, id, void (^)(id, NSError *)) = __atomic_load_n(&orig_##name, __ATOMIC_ACQUIRE); \
        if (fn) fn(s, c, a1, a2, comp); \
    }
#define UNIXNU_DEF_BAA_ERR(name) \
    static id (*orig_##name)(id, SEL, id, NSError *__autoreleasing *); \
    static id hook_##name(id s, SEL c, id a1, NSError *__autoreleasing *err) { \
        char u[256]; if (unixnu_read_anisette_url(u, sizeof(u))) { \
            id b = unixnu_build_ak_baa_attestation_data(unixnu_fetch_anisette_headers()); \
            if (b) { if (err) *err = nil; return b; } \
            if (err) *err = unixnu_anisette_unavailable_error(); return nil; \
        } \
        id (*fn)(id, SEL, id, NSError *__autoreleasing *) = __atomic_load_n(&orig_##name, __ATOMIC_ACQUIRE); \
        return fn ? fn(s, c, a1, err) : nil; \
    }
#define UNIXNU_DEF_ANI_1(name) \
    static void (*orig_##name)(id, SEL, id, void (^)(id, NSError *)); \
    static void hook_##name(id s, SEL c, id a1, void (^comp)(id, NSError *)) { \
        char u[256]; if (comp != nil && unixnu_read_anisette_url(u, sizeof(u))) { unixnu_dispatch_ani_comp(comp); return; } \
        void (*fn)(id, SEL, id, void (^)(id, NSError *)) = __atomic_load_n(&orig_##name, __ATOMIC_ACQUIRE); \
        if (fn) fn(s, c, a1, comp); \
    }
#define UNIXNU_DEF_ANI_2(name) \
    static void (*orig_##name)(id, SEL, id, id, void (^)(id, NSError *)); \
    static void hook_##name(id s, SEL c, id a1, id a2, void (^comp)(id, NSError *)) { \
        char u[256]; if (comp != nil && unixnu_read_anisette_url(u, sizeof(u))) { unixnu_dispatch_ani_comp(comp); return; } \
        void (*fn)(id, SEL, id, id, void (^)(id, NSError *)) = __atomic_load_n(&orig_##name, __ATOMIC_ACQUIRE); \
        if (fn) fn(s, c, a1, a2, comp); \
    }
#define UNIXNU_DEF_YES_0(name, reprov) \
    static void (*orig_##name)(id, SEL, void (^)(BOOL, NSError *)); \
    static void hook_##name(id s, SEL c, void (^comp)(BOOL, NSError *)) { \
        char u[256]; if (comp != nil && unixnu_read_anisette_url(u, sizeof(u))) { unixnu_dispatch_yes_comp(comp, reprov); return; } \
        void (*fn)(id, SEL, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_##name, __ATOMIC_ACQUIRE); \
        if (fn) fn(s, c, comp); \
    }

UNIXNU_DEF_BAA_1(nat_att_req)
UNIXNU_DEF_BAA_1(svc_att_req)
UNIXNU_DEF_BAA_1(svc_iatt_req)
UNIXNU_DEF_BAA_2(svc_att_dev)
UNIXNU_DEF_BAA_1(apc_att_req)
UNIXNU_DEF_BAA_1(apc_att_data)
UNIXNU_DEF_BAA_1(apc_iatt_data)
UNIXNU_DEF_BAA_ERR(apc_att_data_err)
UNIXNU_DEF_BAA_ERR(apc_iatt_data_err)
UNIXNU_DEF_ANI_1(nat_legacy)
UNIXNU_DEF_ANI_2(svc_legacy_dev)
UNIXNU_DEF_ANI_2(svc_legacy_ctx)
UNIXNU_DEF_ANI_1(apc_legacy_comp)
UNIXNU_DEF_YES_0(nat_reset_id, true)
UNIXNU_DEF_YES_0(apc_erase_comp, true)
UNIXNU_DEF_YES_0(apc_reset_id, true)
UNIXNU_DEF_YES_0(apc_refresh_baa, false)

static id (*orig_nat_tq_last_dsid)(id, SEL, NSError *__autoreleasing *);
static id hook_nat_tq_last_dsid(id s, SEL c, NSError *__autoreleasing *err) {
    char u[256]; if (unixnu_read_anisette_url(u, sizeof(u))) {
        id d = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
        if (d) { if (err) *err = nil; return d; }
        if (err) *err = unixnu_anisette_unavailable_error(); return nil;
    }
    id (*fn)(id, SEL, NSError *__autoreleasing *) = __atomic_load_n(&orig_nat_tq_last_dsid, __ATOMIC_ACQUIRE);
    return fn ? fn(s, c, err) : nil;
}
static id (*orig_nat_tq_for_dsid)(id, SEL, unsigned long long, NSError *__autoreleasing *);
static id hook_nat_tq_for_dsid(id s, SEL c, unsigned long long dsid, NSError *__autoreleasing *err) {
    char u[256]; if (unixnu_read_anisette_url(u, sizeof(u))) {
        id d = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
        if (d) { if (err) *err = nil; return d; }
        if (err) *err = unixnu_anisette_unavailable_error(); return nil;
    }
    id (*fn)(id, SEL, unsigned long long, NSError *__autoreleasing *) = __atomic_load_n(&orig_nat_tq_for_dsid, __ATOMIC_ACQUIRE);
    return fn ? fn(s, c, dsid, err) : nil;
}
static void (*orig_svc_ifetch_dev)(id, SEL, BOOL, id, void (^)(id, NSError *));
static void hook_svc_ifetch_dev(id s, SEL c, BOOL p, id dev, void (^comp)(id, NSError *)) {
    char u[256]; if (comp != nil && unixnu_read_anisette_url(u, sizeof(u))) { unixnu_dispatch_ani_comp(comp); return; }
    void (*fn)(id, SEL, BOOL, id, void (^)(id, NSError *)) = __atomic_load_n(&orig_svc_ifetch_dev, __ATOMIC_ACQUIRE);
    if (fn) fn(s, c, p, dev, comp);
}
static id (*orig_svc_sync_dev_data)(id, SEL, id, BOOL);
static id hook_svc_sync_dev_data(id s, SEL c, id dev, BOOL p) {
    char u[256]; if (unixnu_read_anisette_url(u, sizeof(u))) return unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
    id (*fn)(id, SEL, id, BOOL) = __atomic_load_n(&orig_svc_sync_dev_data, __ATOMIC_ACQUIRE);
    return fn ? fn(s, c, dev, p) : nil;
}
static id (*orig_apc_ifetch_err)(id, SEL, BOOL, NSError *__autoreleasing *);
static id hook_apc_ifetch_err(id s, SEL c, BOOL p, NSError *__autoreleasing *err) {
    char u[256]; if (unixnu_read_anisette_url(u, sizeof(u))) {
        id d = unixnu_build_ak_anisette_data(unixnu_fetch_anisette_headers());
        if (d) { if (err) *err = nil; return d; }
        if (err) *err = unixnu_anisette_unavailable_error(); return nil;
    }
    id (*fn)(id, SEL, BOOL, NSError *__autoreleasing *) = __atomic_load_n(&orig_apc_ifetch_err, __ATOMIC_ACQUIRE);
    return fn ? fn(s, c, p, err) : nil;
}
static void (*orig_apc_ifetch_comp)(id, SEL, BOOL, void (^)(id, NSError *));
static void hook_apc_ifetch_comp(id s, SEL c, BOOL p, void (^comp)(id, NSError *)) {
    char u[256]; if (comp != nil && unixnu_read_anisette_url(u, sizeof(u))) { unixnu_dispatch_ani_comp(comp); return; }
    void (*fn)(id, SEL, BOOL, void (^)(id, NSError *)) = __atomic_load_n(&orig_apc_ifetch_comp, __ATOMIC_ACQUIRE);
    if (fn) fn(s, c, p, comp);
}
static void (*orig_apc_sync_comp)(id, SEL, id, void (^)(BOOL, NSError *));
static void hook_apc_sync_comp(id s, SEL c, id sim, void (^comp)(BOOL, NSError *)) {
    char u[256]; if (comp != nil && unixnu_read_anisette_url(u, sizeof(u))) { unixnu_dispatch_yes_comp(comp, false); return; }
    void (*fn)(id, SEL, id, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_apc_sync_comp, __ATOMIC_ACQUIRE);
    if (fn) fn(s, c, sim, comp);
}
static void (*orig_apc_prov_comp)(id, SEL, void (^)(BOOL, NSError *));
static void hook_apc_prov_comp(id s, SEL c, void (^comp)(BOOL, NSError *)) {
    char u[256]; if (comp != nil && unixnu_read_anisette_url(u, sizeof(u))) {
        void (^cb)(BOOL, NSError *) = [comp copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *h = unixnu_fetch_anisette_headers();
            cb(h != nil, h != nil ? nil : unixnu_anisette_unavailable_error());
        });
        return;
    }
    void (*fn)(id, SEL, void (^)(BOOL, NSError *)) = __atomic_load_n(&orig_apc_prov_comp, __ATOMIC_ACQUIRE);
    if (fn) fn(s, c, comp);
}

static void (*orig_ak_add_attest_hdrs)(id, SEL);
static void hook_ak_add_attest_hdrs(id s, SEL c) {
    void (*fn)(id, SEL) = __atomic_load_n(&orig_ak_add_attest_hdrs, __ATOMIC_ACQUIRE);
    if (fn) fn(s, c);
    if ([s isKindOfClass:[NSMutableURLRequest class]]) unixnu_apply_gsa_identity_to_request((NSMutableURLRequest *)s, true);
}
static void (*orig_ak_sign_basic)(id, SEL, NSMutableURLRequest *);
static void hook_ak_sign_basic(id s, SEL c, NSMutableURLRequest *r) {
    void (*fn)(id, SEL, NSMutableURLRequest *) = __atomic_load_n(&orig_ak_sign_basic, __ATOMIC_ACQUIRE);
    if (fn) fn(s, c, r);
    unixnu_apply_gsa_identity_to_request(r, false);
}
static void (*orig_ak_sign_common)(id, SEL, NSMutableURLRequest *);
static void hook_ak_sign_common(id s, SEL c, NSMutableURLRequest *r) {
    void (*fn)(id, SEL, NSMutableURLRequest *) = __atomic_load_n(&orig_ak_sign_common, __ATOMIC_ACQUIRE);
    if (fn) fn(s, c, r);
    unixnu_apply_gsa_identity_to_request(r, true);
}
static NSDictionary *unixnu_align_appleid_hdr_dict(NSDictionary *hdrsIn, NSURL *url, bool include_md) {
    if (url != nil && !unixnu_is_gsa_url(url) && !unixnu_is_icloud_https_url(url)) return hdrsIn;
    NSDictionary *hdrs = unixnu_fetch_anisette_headers();
    if (hdrs == nil) return hdrsIn;
    NSString *gsaCi = hdrs[@"X-UniXNU-GSA-Client-Info"] ?: hdrs[@"X-Redwood-GSA-Client-Info"] ?: hdrs[@"X-MMe-Client-Info"];
    NSString *gsaDev = hdrs[@"X-UniXNU-GSA-Device-Id"] ?: hdrs[@"X-Redwood-GSA-Device-Id"] ?: hdrs[@"X-Mme-Device-Id"];
    NSString *lu = hdrs[@"X-Apple-I-MD-LU"];
    NSMutableDictionary *m = [hdrsIn isKindOfClass:[NSDictionary class]] ? [hdrsIn mutableCopy] : [NSMutableDictionary dictionaryWithCapacity:10];
    if ([gsaCi isKindOfClass:[NSString class]] && gsaCi.length > 0) unixnu_dict_set_ci(m, @"X-MMe-Client-Info", gsaCi);
    if ([gsaDev isKindOfClass:[NSString class]] && gsaDev.length > 0) {
        unixnu_dict_set_ci(m, @"X-Mme-Device-Id", gsaDev);
        unixnu_dict_set_ci(m, @"X-Apple-I-Provisioning-Device-Id", gsaDev);
        if (url != nil && unixnu_is_icloud_https_url(url)) {
            unixnu_dict_set_ci(m, @"Device-UDID", gsaDev);
            unixnu_dict_set_ci(m, @"X-Apple-Device-Id", gsaDev);
        }
    }
    if ([lu isKindOfClass:[NSString class]] && lu.length > 0) unixnu_dict_set_ci(m, @"X-Apple-I-MD-LU", lu);
    if (include_md) {
        NSString *mid = hdrs[@"X-Apple-I-MD-M"], *otp = hdrs[@"X-Apple-I-MD"], *ri = [hdrs[@"X-Apple-I-MD-RINFO"] description];
        if ([mid isKindOfClass:[NSString class]] && mid.length > 0) unixnu_dict_set_ci(m, @"X-Apple-I-MD-M", mid);
        if ([otp isKindOfClass:[NSString class]] && otp.length > 0) unixnu_dict_set_ci(m, @"X-Apple-I-MD", otp);
        if ([ri isKindOfClass:[NSString class]] && ri.length > 0) unixnu_dict_set_ci(m, @"X-Apple-I-MD-RINFO", ri);
    }
    return [m copy];
}

static NSDictionary *(*orig_ak_sess_hdrs_sync)(id, SEL, id);
static NSDictionary *hook_ak_sess_hdrs_sync(id s, SEL c, id req) {
    NSDictionary *(*fn)(id, SEL, id) = __atomic_load_n(&orig_ak_sess_hdrs_sync, __ATOMIC_ACQUIRE);
    NSDictionary *hdrs = fn ? fn(s, c, req) : nil;
    return [req isKindOfClass:[NSURLRequest class]] ? unixnu_align_appleid_hdr_dict(hdrs, [(NSURLRequest *)req URL], true) : hdrs;
}
static void (*orig_ak_sess_hdrs_async)(id, SEL, id, id, id, void (^)(BOOL, NSDictionary *));
static void hook_ak_sess_hdrs_async(id s, SEL c, id sess, id task, id resp, void (^comp)(BOOL, NSDictionary *)) {
    void (*fn)(id, SEL, id, id, id, void (^)(BOOL, NSDictionary *)) = __atomic_load_n(&orig_ak_sess_hdrs_async, __ATOMIC_ACQUIRE);
    if (!fn) { if (comp) comp(NO, nil); return; }
    NSURL *u = nil;
    if (task != nil) {
        id req = [task respondsToSelector:@selector(currentRequest)] ? ((id (*)(id, SEL))objc_msgSend)(task, @selector(currentRequest)) : nil;
        if (!req && [task respondsToSelector:@selector(originalRequest)]) req = ((id (*)(id, SEL))objc_msgSend)(task, @selector(originalRequest));
        if ([req isKindOfClass:[NSURLRequest class]]) u = [(NSURLRequest *)req URL];
    }
    if (!comp || !u || (!unixnu_is_gsa_url(u) && !unixnu_is_icloud_https_url(u))) { fn(s, c, sess, task, resp, comp); return; }
    void (^cb)(BOOL, NSDictionary *) = [comp copy];
    fn(s, c, sess, task, resp, ^(BOOL retry, NSDictionary *hIn) {
        cb(retry, (retry || [hIn isKindOfClass:[NSDictionary class]]) ? unixnu_align_appleid_hdr_dict(hIn, u, true) : hIn);
    });
}
static void (*orig_ak_sess_req_or_hdrs_async)(id, SEL, id, id, id, void (^)(BOOL, NSDictionary *, NSURLRequest *));
static void hook_ak_sess_req_or_hdrs_async(id s, SEL c, id sess, id task, id resp, void (^comp)(BOOL, NSDictionary *, NSURLRequest *)) {
    void (*fn)(id, SEL, id, id, id, void (^)(BOOL, NSDictionary *, NSURLRequest *)) = __atomic_load_n(&orig_ak_sess_req_or_hdrs_async, __ATOMIC_ACQUIRE);
    if (!fn) { if (comp) comp(NO, nil, nil); return; }
    NSURL *u = nil;
    if (task != nil) {
        id req = [task respondsToSelector:@selector(currentRequest)] ? ((id (*)(id, SEL))objc_msgSend)(task, @selector(currentRequest)) : nil;
        if (!req && [task respondsToSelector:@selector(originalRequest)]) req = ((id (*)(id, SEL))objc_msgSend)(task, @selector(originalRequest));
        if ([req isKindOfClass:[NSURLRequest class]]) u = [(NSURLRequest *)req URL];
    }
    if (!comp || !u || (!unixnu_is_gsa_url(u) && !unixnu_is_icloud_https_url(u))) { fn(s, c, sess, task, resp, comp); return; }
    void (^cb)(BOOL, NSDictionary *, NSURLRequest *) = [comp copy];
    fn(s, c, sess, task, resp, ^(BOOL retry, NSDictionary *hIn, NSURLRequest *rIn) {
        NSDictionary *hOut = (retry || [hIn isKindOfClass:[NSDictionary class]]) ? unixnu_align_appleid_hdr_dict(hIn, u, true) : hIn;
        NSURLRequest *rOut = rIn;
        if ([rIn isKindOfClass:[NSURLRequest class]]) {
            NSURL *ru = rIn.URL;
            if (ru && (unixnu_is_gsa_url(ru) || unixnu_is_icloud_https_url(ru))) {
                NSMutableURLRequest *mr = [rIn mutableCopy];
                if (mr) { unixnu_apply_gsa_identity_to_request(mr, true); rOut = [mr copy]; }
            }
        }
        cb(retry, hOut, rOut);
    });
}
static id (*orig_ak_generate_login_code)(id, SEL, NSError **);
static id hook_ak_generate_login_code(id s, SEL c, NSError **errOut) {
    if (g_is_akd) {
        NSDictionary *resp = unixnu_loopback_anisette_get("/login_code", true);
        if ([resp isKindOfClass:[NSDictionary class]]) {
            id codeObj = resp[@"code"] ?: resp[@"login_code"];
            uint32_t code = 0; bool ok = false;
            if ([codeObj isKindOfClass:[NSNumber class]]) { code = [(NSNumber *)codeObj unsignedIntValue]; ok = true; }
            else if ([codeObj isKindOfClass:[NSString class]] && [(NSString *)codeObj length] > 0) {
                code = (uint32_t)strtoul([(NSString *)codeObj UTF8String], NULL, 10); ok = true;
            }
            if (ok && code <= 999999u) { if (errOut) *errOut = nil; return [NSNumber numberWithUnsignedInt:code]; }
        }
    }
    id (*fn)(id, SEL, NSError **) = __atomic_load_n(&orig_ak_generate_login_code, __ATOMIC_ACQUIRE);
    return fn ? fn(s, c, errOut) : nil;
}
static double (*orig_ids_signin_timeout)(id, SEL);
static double hook_ids_signin_timeout(id s, SEL c) {
    double (*fn)(id, SEL) = __atomic_load_n(&orig_ids_signin_timeout, __ATOMIC_ACQUIRE);
    double orig = fn ? fn(s, c) : 5.0;
    return (orig > 5.0 || orig <= 0.0) ? 5.0 : orig;
}
static void (*orig_ids_signin_cred)(id, SEL, id, id, unsigned long long, BOOL, id);
static void hook_ids_signin_cred(id s, SEL c, id u, id cr, unsigned long long svc, BOOL w, id comp) {
    (void)w;
    void (*fn)(id, SEL, id, id, unsigned long long, BOOL, id) = __atomic_load_n(&orig_ids_signin_cred, __ATOMIC_ACQUIRE);
    if (fn) fn(s, c, u, cr, svc, NO, comp);
}
static void (*orig_ids_signin_user)(id, SEL, id, unsigned long long, BOOL, id);
static void hook_ids_signin_user(id s, SEL c, id u, unsigned long long svc, BOOL w, id comp) {
    (void)w;
    void (*fn)(id, SEL, id, unsigned long long, BOOL, id) = __atomic_load_n(&orig_ids_signin_user, __ATOMIC_ACQUIRE);
    if (fn) fn(s, c, u, svc, NO, comp);
}

static void
install_auth_hooks(void)
{
    /* AKNativeAnisetteService */
    (void)unixnu_swizzle_method("AKNativeAnisetteService",
                                "fetchAnisetteDataAndProvisionIfNecessary:withCompletion:",
                                false, (IMP)hook_nat_fetch_anisette, (IMP *)&orig_nat_fetch_anisette);
    (void)unixnu_swizzle_method("AKNativeAnisetteService", "provisionAnisetteWithCompletion:",
                                false, (IMP)hook_nat_prov, (IMP *)&orig_nat_prov);
    (void)unixnu_swizzle_method("AKNativeAnisetteService", "syncAnisetteWithSIMData:completion:",
                                false, (IMP)hook_nat_sync, (IMP *)&orig_nat_sync);
    (void)unixnu_swizzle_method("AKNativeAnisetteService", "eraseAnisetteWithCompletion:",
                                false, (IMP)hook_nat_erase, (IMP *)&orig_nat_erase);
    (void)unixnu_swizzle_method("AKNativeAnisetteService", "_isProcessExemptedFromVMBAA",
                                false, (IMP)hook_nat_vm_baa_exempt, (IMP *)&orig_nat_vm_baa_exempt);

    /* BAA exemption */
    (void)unixnu_swizzle_method("AKDevice", "isStrongDeviceIdentitySupported",
                                false, (IMP)hook_ak_device_strong_id, (IMP *)&orig_ak_device_strong_id);
    (void)unixnu_swizzle_method("AKStrongDeviceIdentitySigner",
                                "_shouldExcludeBAAForProcessName:requestHostName:completion:",
                                false, (IMP)hook_ak_should_exclude_baa, (IMP *)&orig_ak_should_exclude_baa);

    /* AKAnisetteProvisioningService (akd XPC delegate) */
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService",
                                "fetchAnisetteDataForContext:provisionIfNecessary:withCompletion:",
                                false, (IMP)hook_svc_fetch, (IMP *)&orig_svc_fetch);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService",
                                "fetchAnisetteDataAndProvisionIfNecessary:device:completion:",
                                false, (IMP)hook_svc_fetch_dev, (IMP *)&orig_svc_fetch_dev);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService",
                                "provisionAnisetteForContext:withCompletion:",
                                false, (IMP)hook_svc_prov_ctx, (IMP *)&orig_svc_prov_ctx);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService",
                                "provisionAnisetteForDevice:completion:",
                                false, (IMP)hook_svc_prov_dev, (IMP *)&orig_svc_prov_dev);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService",
                                "syncAnisetteForContext:withSIMData:completion:",
                                false, (IMP)hook_svc_sync_ctx, (IMP *)&orig_svc_sync_ctx);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService",
                                "syncAnisetteWithSIMData:device:completion:",
                                false, (IMP)hook_svc_sync_dev, (IMP *)&orig_svc_sync_dev);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService",
                                "eraseAnisetteForDevice:completion:",
                                false, (IMP)hook_svc_erase_dev, (IMP *)&orig_svc_erase_dev);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService",
                                "resetDeviceIdentityWithCompletion:",
                                false, (IMP)hook_svc_reset_id, (IMP *)&orig_svc_reset_id);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService",
                                "setTimeAdjustmentWithServerTime:completion:",
                                false, (IMP)hook_svc_set_time_adj, (IMP *)&orig_svc_set_time_adj);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService",
                                "refreshBAADeviceTokenWithCompletion:",
                                false, (IMP)hook_svc_refresh_baa, (IMP *)&orig_svc_refresh_baa);

    /* AKAnisetteProvisioningController (client-side AuthKit) */
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "anisetteDataWithError:",
                                false, (IMP)hook_apc_data_err, (IMP *)&orig_apc_data_err);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "anisetteDataWithCompletion:",
                                false, (IMP)hook_apc_data_comp, (IMP *)&orig_apc_data_comp);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "anisetteDataForURLRequest:error:",
                                false, (IMP)hook_apc_req_err, (IMP *)&orig_apc_req_err);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "anisetteDataForURLRequest:completion:",
                                false, (IMP)hook_apc_req_comp, (IMP *)&orig_apc_req_comp);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController",
                                "fetchAnisetteDataAndProvisionIfNecessary:error:",
                                false, (IMP)hook_apc_fetch_err, (IMP *)&orig_apc_fetch_err);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController",
                                "fetchAnisetteDataAndProvisionIfNecessary:withCompletion:",
                                false, (IMP)hook_apc_fetch_comp, (IMP *)&orig_apc_fetch_comp);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController",
                                "setTimeAdjustmentWithServerTime:completion:",
                                false, (IMP)hook_apc_set_time_adj, (IMP *)&orig_apc_set_time_adj);

    /* AKAppleIDPushHelperService (APNs token fast-nil, cmd=100 guard, optional token file) */
    if (g_is_akd) {
        (void)unixnu_swizzle_method("AKAppleIDPushHelperService", "_publicAPSToken",
                                    false, (IMP)hook_ak_public_aps_token, (IMP *)&orig_ak_public_aps_token);
        (void)unixnu_swizzle_method("AKAppleIDPushHelperService", "_shouldProcessPushMessage:withAccount:",
                                    false, (IMP)hook_ak_should_process_push, (IMP *)&orig_ak_should_process_push);
        (void)unixnu_swizzle_method("AIASSession",
                                    "requestWithURL:data:clientInfo:proxiedClientInfo:companionClientInfo:"
                                    "appleITeamId:appleIClientId:additionalHeaders:",
                                    false, (IMP)hook_aias_request_with_url, (IMP *)&orig_aias_req_with_url);
    }
    (void)unixnu_swizzle_method("AKAppleIDPushHelperService", "publicAPSTokenString",
                                false, (IMP)hook_ak_public_aps_token_string,
                                (IMP *)&orig_ak_public_aps_token_string);

    (void)unixnu_swizzle_method("AKBAAAttestationData", "updateFromAnisetteData:", false, (IMP)hook_baa_update_from_anisette, (IMP *)&orig_baa_update_from_anisette);
    (void)unixnu_swizzle_method("AKBAAAttestationData", "encodeWithCoder:", false, (IMP)hook_baa_encode_with_coder, (IMP *)&orig_baa_encode_with_coder);
    (void)unixnu_swizzle_method("AKBAAAttestationData", "allHeaders", false, (IMP)hook_baa_all_headers, (IMP *)&orig_baa_all_headers);
    (void)unixnu_swizzle_method("AKNativeAnisetteService", "fetchAttestationDataForRequestData:completion:", false, (IMP)hook_nat_att_req, (IMP *)&orig_nat_att_req);
    (void)unixnu_swizzle_method("AKNativeAnisetteService", "_tq_anisetteDataWithRoutingInfoForLastKnownDSIDWithError:", false, (IMP)hook_nat_tq_last_dsid, (IMP *)&orig_nat_tq_last_dsid);
    (void)unixnu_swizzle_method("AKNativeAnisetteService", "_tq_anisetteDataForDSID:withError:", false, (IMP)hook_nat_tq_for_dsid, (IMP *)&orig_nat_tq_for_dsid);
    (void)unixnu_swizzle_method("AKNativeAnisetteService", "legacyAnisetteDataForDSID:withCompletion:", false, (IMP)hook_nat_legacy, (IMP *)&orig_nat_legacy);
    (void)unixnu_swizzle_method("AKNativeAnisetteService", "resetDeviceIdentityWithCompletion:", false, (IMP)hook_nat_reset_id, (IMP *)&orig_nat_reset_id);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService", "attestationDataForRequestData:completion:", false, (IMP)hook_svc_att_req, (IMP *)&orig_svc_att_req);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService", "_attestationDataForRequestData:completion:", false, (IMP)hook_svc_iatt_req, (IMP *)&orig_svc_iatt_req);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService", "attestationDataForDevice:withRequest:completion:", false, (IMP)hook_svc_att_dev, (IMP *)&orig_svc_att_dev);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService", "_fetchAnisetteDataAndProvisionIfNecessary:device:completion:", false, (IMP)hook_svc_ifetch_dev, (IMP *)&orig_svc_ifetch_dev);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService", "anisetteDataForDevice:provisionIfNecessary:", false, (IMP)hook_svc_sync_dev_data, (IMP *)&orig_svc_sync_dev_data);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService", "legacyAnisetteDataForDSID:device:completion:", false, (IMP)hook_svc_legacy_dev, (IMP *)&orig_svc_legacy_dev);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningService", "legacyAnisetteDataForContext:DSID:withCompletion:", false, (IMP)hook_svc_legacy_ctx, (IMP *)&orig_svc_legacy_ctx);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "attestationDataForRequest:completion:", false, (IMP)hook_apc_att_req, (IMP *)&orig_apc_att_req);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "attestationDataForRequestData:completion:", false, (IMP)hook_apc_att_data, (IMP *)&orig_apc_att_data);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "_attestationDataForRequestData:completion:", false, (IMP)hook_apc_iatt_data, (IMP *)&orig_apc_iatt_data);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "attestationDataForRequestData:error:", false, (IMP)hook_apc_att_data_err, (IMP *)&orig_apc_att_data_err);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "_attestationDataForRequestData:error:", false, (IMP)hook_apc_iatt_data_err, (IMP *)&orig_apc_iatt_data_err);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "_fetchAnisetteDataAndProvisionIfNecessary:error:", false, (IMP)hook_apc_ifetch_err, (IMP *)&orig_apc_ifetch_err);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "_fetchAnisetteDataAndProvisionIfNecessary:withCompletion:", false, (IMP)hook_apc_ifetch_comp, (IMP *)&orig_apc_ifetch_comp);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "legacyAnisetteDataForDSID:withCompletion:", false, (IMP)hook_apc_legacy_comp, (IMP *)&orig_apc_legacy_comp);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "syncWithSIMData:completion:", false, (IMP)hook_apc_sync_comp, (IMP *)&orig_apc_sync_comp);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "eraseWithCompletion:", false, (IMP)hook_apc_erase_comp, (IMP *)&orig_apc_erase_comp);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "resetDeviceIdentityWithCompletion:", false, (IMP)hook_apc_reset_id, (IMP *)&orig_apc_reset_id);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "refreshBAADeviceTokenWithCompletion:", false, (IMP)hook_apc_refresh_baa, (IMP *)&orig_apc_refresh_baa);
    (void)unixnu_swizzle_method("AKAnisetteProvisioningController", "provisionWithCompletion:", false, (IMP)hook_apc_prov_comp, (IMP *)&orig_apc_prov_comp);
    (void)unixnu_swizzle_method("NSMutableURLRequest", "ak_addAttestationDataHeaders", false, (IMP)hook_ak_add_attest_hdrs, (IMP *)&orig_ak_add_attest_hdrs);
    (void)unixnu_swizzle_method("AKAppleIDServerResourceLoadDelegate", "signRequestWithBasicHeaders:", false, (IMP)hook_ak_sign_basic, (IMP *)&orig_ak_sign_basic);
    (void)unixnu_swizzle_method("AKAppleIDServerResourceLoadDelegate", "signRequestWithCommonHeaders:", false, (IMP)hook_ak_sign_common, (IMP *)&orig_ak_sign_common);
    (void)unixnu_swizzle_method("AKAppleIDSession", "appleIDHeadersForRequest:", false, (IMP)hook_ak_sess_hdrs_sync, (IMP *)&orig_ak_sess_hdrs_sync);
    (void)unixnu_swizzle_method("AKAppleIDSession", "URLSession:task:getAppleIDHeadersForResponse:completionHandler:", false, (IMP)hook_ak_sess_hdrs_async, (IMP *)&orig_ak_sess_hdrs_async);
    (void)unixnu_swizzle_method("AKAppleIDSession", "URLSession:task:getAppleIDRequestOrHeadersForResponse:completionHandler:", false, (IMP)hook_ak_sess_req_or_hdrs_async, (IMP *)&orig_ak_sess_req_or_hdrs_async);
    if (g_is_akd) { (void)unixnu_swizzle_method("AKAppleIDCodeGenerator", "generateLoginCode:", true, (IMP)hook_ak_generate_login_code, (IMP *)&orig_ak_generate_login_code); }
    (void)unixnu_swizzle_method("IDSSignInController", "signInTimeout", false, (IMP)hook_ids_signin_timeout, (IMP *)&orig_ids_signin_timeout);
    (void)unixnu_swizzle_method("IDSSignInController", "signInUsername:withProvidedCredential:onService:waitUntilRegistered:completion:", false, (IMP)hook_ids_signin_cred, (IMP *)&orig_ids_signin_cred);
    (void)unixnu_swizzle_method("IDSSignInController", "signInUsername:onService:waitUntilRegistered:withCompletion:", false, (IMP)hook_ids_signin_user, (IMP *)&orig_ids_signin_user);

    /* AuthKit + AppleAccount request alignment (strictly GSA & *.icloud.com) */
    (void)unixnu_swizzle_method("AKAppleIDServerResourceLoadDelegate", "signRequest:",
                                false, (IMP)hook_ak_sign_request, (IMP *)&orig_ak_sign_request);
    (void)unixnu_swizzle_method("NSMutableURLRequest", "ak_addAnisetteHeaders",
                                false, (IMP)hook_ak_add_ani_hdrs, (IMP *)&orig_ak_add_ani_hdrs);
    (void)unixnu_swizzle_method("NSMutableURLRequest", "ak_addClientInfoHeader",
                                false, (IMP)hook_ak_add_client_info_hdr, (IMP *)&orig_ak_add_client_info_hdr);
    (void)unixnu_swizzle_method("NSMutableURLRequest", "ak_addDeviceUDIDHeader",
                                false, (IMP)hook_ak_add_dev_udid_hdr, (IMP *)&orig_ak_add_dev_udid_hdr);
    (void)unixnu_swizzle_method("NSMutableURLRequest", "ak_addProvisioningUDIDHeader",
                                false, (IMP)hook_ak_add_prov_udid_hdr, (IMP *)&orig_ak_add_prov_udid_hdr);
    (void)unixnu_swizzle_method("NSMutableURLRequest", "aa_addDeviceIDHeader",
                                false, (IMP)hook_aa_add_devid_hdr, (IMP *)&orig_aa_add_devid_hdr);
    (void)unixnu_swizzle_method("AADeviceProvisioningSession", "deviceProvisioningInfo",
                                false, (IMP)hook_aa_dev_prov_info, (IMP *)&orig_aa_dev_prov_info);
    /* Native macOS AAAbsintheSigner works in-process and is required by setup.icloud.com (400 without it). */
    (void)unixnu_swizzle_method("AADeviceInfo", "serialNumber",
                                false, (IMP)hook_aa_devinfo_serial, (IMP *)&orig_aa_devinfo_serial);
    (void)unixnu_swizzle_method("AKDevice", "serialNumber",
                                false, (IMP)hook_ak_dev_serial, (IMP *)&orig_ak_dev_serial);
    (void)unixnu_swizzle_method("AARequest", "urlRequest",
                                false, (IMP)hook_aa_base_req, (IMP *)&orig_aa_base_req);
    (void)unixnu_swizzle_method("AALoginDelegatesRequest", "urlRequest",
                                false, (IMP)hook_aa_login_delegates_req, (IMP *)&orig_aa_login_delegates_req);
    (void)unixnu_swizzle_method("AALoginAccountRequest", "urlRequest",
                                false, (IMP)hook_aa_login_acct_req, (IMP *)&orig_aa_login_acct_req);
    (void)unixnu_swizzle_method("AAURLSessionContext",
                                "URLSession:task:getAppleIDHeadersForResponse:completionHandler:",
                                false, (IMP)hook_aa_ctx_appleid_hdrs, (IMP *)&orig_aa_ctx_appleid_hdrs);
}

/* ============================================================================
 * Module 4: cdpd Non-SEP Interactive CDP/Octagon Guard (strictly cdpd)
 * ============================================================================ */

static bool
unixnu_cdpd_guard_enabled(void)
{
    if (g_disabled) {
        return false;
    }
    int fd = unixnu_open_retry(UNIXNU_AUTH_CDPD_GUARD_PATH, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        return true;
    }
    char raw[16];
    ssize_t n = read(fd, raw, sizeof(raw) - 1u);
    close(fd);
    if (n <= 0) {
        return true;
    }
    raw[n] = '\0';
    return raw[0] != '0';
}

static void (*orig_cdpd_handle_state)(id, SEL, id, id, void (^)(BOOL, BOOL, NSError *));
static void
hook_cdpd_handle_state(id self, SEL _cmd, id ctx, id uiProvider, void (^completion)(BOOL, BOOL, NSError *))
{
    if (g_is_cdpd && uiProvider != nil && unixnu_cdpd_guard_enabled()) {
        if (completion != nil) {
            void (^cb)(BOOL, BOOL, NSError *) = [completion copy];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                cb(YES, NO, nil);
            });
        }
        return;
    }
    void (*fn)(id, SEL, id, id, void (^)(BOOL, BOOL, NSError *)) =
        __atomic_load_n(&orig_cdpd_handle_state, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, ctx, uiProvider, completion);
}

static void (*orig_cdpd_repair_cdp)(id, SEL, id, id, void (^)(BOOL, NSError *));
static void
hook_cdpd_repair_cdp(id self, SEL _cmd, id ctx, id uiProvider, void (^completion)(BOOL, NSError *))
{
    if (g_is_cdpd && uiProvider != nil && unixnu_cdpd_guard_enabled()) {
        if (completion != nil) {
            void (^cb)(BOOL, NSError *) = [completion copy];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                cb(YES, nil);
            });
        }
        return;
    }
    void (*fn)(id, SEL, id, id, void (^)(BOOL, NSError *)) =
        __atomic_load_n(&orig_cdpd_repair_cdp, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, ctx, uiProvider, completion);
}

static void (*orig_cdpd_repair_pdp)(id, SEL, id, id, void (^)(BOOL, NSError *));
static void
hook_cdpd_repair_pdp(id self, SEL _cmd, id ctx, id uiProvider, void (^completion)(BOOL, NSError *))
{
    if (g_is_cdpd && uiProvider != nil && unixnu_cdpd_guard_enabled()) {
        if (completion != nil) {
            void (^cb)(BOOL, NSError *) = [completion copy];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                cb(YES, nil);
            });
        }
        return;
    }
    void (*fn)(id, SEL, id, id, void (^)(BOOL, NSError *)) =
        __atomic_load_n(&orig_cdpd_repair_pdp, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, ctx, uiProvider, completion);
}

static void (*orig_cdpd_should_repair)(id, SEL, id, BOOL, void (^)(BOOL, NSError *));
static void
hook_cdpd_should_repair(id self, SEL _cmd, id ctx, BOOL forceFetch, void (^completion)(BOOL, NSError *))
{
    if (g_is_cdpd && unixnu_cdpd_guard_enabled()) {
        if (completion != nil) {
            void (^cb)(BOOL, NSError *) = [completion copy];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                cb(NO, nil);
            });
        }
        return;
    }
    void (*fn)(id, SEL, id, BOOL, void (^)(BOOL, NSError *)) =
        __atomic_load_n(&orig_cdpd_should_repair, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, ctx, forceFetch, completion);
}

static void (*orig_cdpd_should_auth_repair)(id, SEL, id, BOOL, void (^)(BOOL, NSError *));
static void
hook_cdpd_should_auth_repair(id self, SEL _cmd, id ctx, BOOL forceFetch, void (^completion)(BOOL, NSError *))
{
    if (g_is_cdpd && unixnu_cdpd_guard_enabled()) {
        if (completion != nil) {
            void (^cb)(BOOL, NSError *) = [completion copy];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                cb(NO, nil);
            });
        }
        return;
    }
    void (*fn)(id, SEL, id, BOOL, void (^)(BOOL, NSError *)) =
        __atomic_load_n(&orig_cdpd_should_auth_repair, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, ctx, forceFetch, completion);
}

static void (*orig_cdpd_should_silent_escrow)(id, SEL, id, BOOL, void (^)(BOOL, NSError *));
static void
hook_cdpd_should_silent_escrow(id self, SEL _cmd, id ctx, BOOL usingCache, void (^completion)(BOOL, NSError *))
{
    if (g_is_cdpd && unixnu_cdpd_guard_enabled()) {
        if (completion != nil) {
            void (^cb)(BOOL, NSError *) = [completion copy];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                cb(NO, nil);
            });
        }
        return;
    }
    void (*fn)(id, SEL, id, BOOL, void (^)(BOOL, NSError *)) =
        __atomic_load_n(&orig_cdpd_should_silent_escrow, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, ctx, usingCache, completion);
}

static void (*orig_cdpd_post_followup)(id, SEL, id, void (^)(BOOL, NSError *));
static void
hook_cdpd_post_followup(id self, SEL _cmd, id fctx, void (^completion)(BOOL, NSError *))
{
    if (g_is_cdpd && unixnu_cdpd_guard_enabled()) {
        if (completion != nil) {
            void (^cb)(BOOL, NSError *) = [completion copy];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                cb(YES, nil);
            });
        }
        return;
    }
    void (*fn)(id, SEL, id, void (^)(BOOL, NSError *)) =
        __atomic_load_n(&orig_cdpd_post_followup, __ATOMIC_ACQUIRE);
    if (fn != NULL) fn(self, _cmd, fctx, completion);
}

static BOOL (*orig_cdpd_allow_enroll)(id, SEL);
static BOOL
hook_cdpd_allow_enroll(id self, SEL _cmd)
{
    if (g_is_cdpd && unixnu_cdpd_guard_enabled()) {
        return NO;
    }
    BOOL (*fn)(id, SEL) = __atomic_load_n(&orig_cdpd_allow_enroll, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : NO;
}

static void
install_cdpd_hooks(void)
{
    (void)unixnu_swizzle_method("CDPDClientHandler",
                                "handleCloudDataProtectionStateWithContext:uiProvider:completion:",
                                false, (IMP)hook_cdpd_handle_state, (IMP *)&orig_cdpd_handle_state);
    (void)unixnu_swizzle_method("CDPDClientHandler",
                                "repairCloudDataProtectionStateWithContext:uiProvider:completion:",
                                false, (IMP)hook_cdpd_repair_cdp, (IMP *)&orig_cdpd_repair_cdp);
    (void)unixnu_swizzle_method("CDPDClientHandler",
                                "repairPDPStateWithContext:uiProvider:completion:",
                                false, (IMP)hook_cdpd_repair_pdp, (IMP *)&orig_cdpd_repair_pdp);
    (void)unixnu_swizzle_method("CDPDClientHandler",
                                "shouldPerformRepairForContext:forceFetch:completion:",
                                false, (IMP)hook_cdpd_should_repair, (IMP *)&orig_cdpd_should_repair);
    (void)unixnu_swizzle_method("CDPDClientHandler",
                                "shouldPerformAuthenticatedRepairForContext:forceFetch:completion:",
                                false, (IMP)hook_cdpd_should_auth_repair, (IMP *)&orig_cdpd_should_auth_repair);
    (void)unixnu_swizzle_method("CDPDClientHandler",
                                "shouldPerformSilentEscrowRecordRepairForContext:usingCache:completion:",
                                false, (IMP)hook_cdpd_should_silent_escrow, (IMP *)&orig_cdpd_should_silent_escrow);
    (void)unixnu_swizzle_method("CDPDClientHandler",
                                "postFollowUpWithContext:completion:",
                                false, (IMP)hook_cdpd_post_followup, (IMP *)&orig_cdpd_post_followup);
    (void)unixnu_swizzle_method("CDPDStateMachine", "shouldAllowEnrollment",
                                false, (IMP)hook_cdpd_allow_enroll, (IMP *)&orig_cdpd_allow_enroll);
}

/* ============================================================================
 * Module 5: cloudd Personal Persona, *.icloud.com C2 Alignment & HTTP/3 Guard
 * ============================================================================ */

static NSString *
unixnu_normalize_persona_id(NSString *val)
{
    if (val != nil && [val caseInsensitiveCompare:@UNIXNU_LEGACY_SYNTH_PERSONA] == NSOrderedSame) {
        return @UNIXNU_PERSONAL_PERSONA_FALLBACK;
    }
    return val;
}

static NSString *(*orig_ckpersona_identifier)(id, SEL);
static NSString *
hook_ckpersona_identifier(id self, SEL _cmd)
{
    NSString *(*fn)(id, SEL) = __atomic_load_n(&orig_ckpersona_identifier, __ATOMIC_ACQUIRE);
    NSString *val = fn != NULL ? fn(self, _cmd) : nil;
    return unixnu_normalize_persona_id(val);
}

static id (*orig_ckp_with_id_err)(id, SEL, id, NSError *__autoreleasing *);
static id
hook_ckp_with_id_err(id self, SEL _cmd, id ident, NSError *__autoreleasing *err)
{
    id (*fn)(id, SEL, id, NSError *__autoreleasing *) = __atomic_load_n(&orig_ckp_with_id_err, __ATOMIC_ACQUIRE);
    id useIdent = [ident isKindOfClass:[NSString class]] ? unixnu_normalize_persona_id((NSString *)ident) : ident;
    return fn != NULL ? fn(self, _cmd, useIdent, err) : nil;
}

static id (*orig_um_attr_for_str)(id, SEL, id);
static id
hook_um_attr_for_str(id self, SEL _cmd, id ident)
{
    id (*fn)(id, SEL, id) = __atomic_load_n(&orig_um_attr_for_str, __ATOMIC_ACQUIRE);
    id useIdent = [ident isKindOfClass:[NSString class]] ? unixnu_normalize_persona_id((NSString *)ident) : ident;
    return fn != NULL ? fn(self, _cmd, useIdent) : nil;
}

static id (*orig_um_attr_for_str_err)(id, SEL, id, NSError *__autoreleasing *);
static id
hook_um_attr_for_str_err(id self, SEL _cmd, id ident, NSError *__autoreleasing *err)
{
    id (*fn)(id, SEL, id, NSError *__autoreleasing *) =
        __atomic_load_n(&orig_um_attr_for_str_err, __ATOMIC_ACQUIRE);
    id useIdent = [ident isKindOfClass:[NSString class]] ? unixnu_normalize_persona_id((NSString *)ident) : ident;
    return fn != NULL ? fn(self, _cmd, useIdent, err) : nil;
}

static id (*orig_c2_copy_decorate_req)(id, SEL, id);
static id
hook_c2_copy_decorate_req(id self, SEL _cmd, id req)
{
    id (*fn)(id, SEL, id) = __atomic_load_n(&orig_c2_copy_decorate_req, __ATOMIC_ACQUIRE);
    id decorated = fn != NULL ? fn(self, _cmd, req) : nil;
    if (g_is_cloudd && !g_disabled && decorated != nil && [decorated isKindOfClass:[NSURLRequest class]]) {
        NSURLRequest *ureq = (NSURLRequest *)decorated;
        NSURL *url = ureq.URL;
        if (unixnu_is_icloud_https_url(url) && [decorated isKindOfClass:[NSMutableURLRequest class]]) {
            NSDictionary *ani = unixnu_fetch_anisette_headers();
            NSString *gsaCi = ani[@"X-UniXNU-GSA-Client-Info"] ?: ani[@"X-Redwood-GSA-Client-Info"] ?: ani[@"X-MMe-Client-Info"];
            NSString *gsaDevId = ani[@"X-UniXNU-GSA-Device-Id"] ?: ani[@"X-Redwood-GSA-Device-Id"] ?: ani[@"X-Mme-Device-Id"];
            if ([gsaCi isKindOfClass:[NSString class]] && gsaCi.length > 0 &&
                [gsaDevId isKindOfClass:[NSString class]] && gsaDevId.length > 0) {
                NSMutableURLRequest *mreq = (NSMutableURLRequest *)decorated;
                [mreq setValue:gsaCi forHTTPHeaderField:@"X-MMe-Client-Info"];
                if ([mreq valueForHTTPHeaderField:@"X-CloudKit-DeviceID"] != nil) {
                    [mreq setValue:gsaDevId forHTTPHeaderField:@"X-CloudKit-DeviceID"];
                }
                if ([mreq valueForHTTPHeaderField:@"X-Mme-Device-Id"] != nil) {
                    [mreq setValue:gsaDevId forHTTPHeaderField:@"X-Mme-Device-Id"];
                }
                if ([mreq valueForHTTPHeaderField:@"X-Apple-Device-Id"] != nil) {
                    [mreq setValue:gsaDevId forHTTPHeaderField:@"X-Apple-Device-Id"];
                }
            }
        }
        if (unixnu_is_icloud_content_url(url)) {
            SEL setH3 = sel_registerName("setAssumesHTTP3Capable:");
            if ([decorated respondsToSelector:setH3]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(decorated, setH3, NO);
            }
        }
    }
    return decorated;
}

static void (*orig_c2_set_http3)(id, SEL, BOOL);
static void
hook_c2_set_http3(id self, SEL _cmd, BOOL enabled)
{
    void (*fn)(id, SEL, BOOL) = __atomic_load_n(&orig_c2_set_http3, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, (g_is_cloudd && !g_disabled) ? NO : enabled);
    }
}

static void
install_cloudd_hooks(void)
{
    (void)unixnu_swizzle_method("CKPersona", "identifier", false,
                                (IMP)hook_ckpersona_identifier, (IMP *)&orig_ckpersona_identifier);
    (void)unixnu_swizzle_method("CKPersona", "personaWithIdentifier:error:", true,
                                (IMP)hook_ckp_with_id_err, (IMP *)&orig_ckp_with_id_err);
    (void)unixnu_swizzle_method("UMUserPersonaAttributes", "personaAttributesForPersonaUniqueString:", true,
                                (IMP)hook_um_attr_for_str, (IMP *)&orig_um_attr_for_str);
    (void)unixnu_swizzle_method("UMUserPersonaAttributes",
                                "personaAttributesForPersonaUniqueString:withError:", true,
                                (IMP)hook_um_attr_for_str_err, (IMP *)&orig_um_attr_for_str_err);
    (void)unixnu_swizzle_method("C2RequestOptions", "copyAndDecorateRequest:", false,
                                (IMP)hook_c2_copy_decorate_req, (IMP *)&orig_c2_copy_decorate_req);
    (void)unixnu_swizzle_method("C2RequestOptions", "set_allowsHTTP3:", false,
                                (IMP)hook_c2_set_http3, (IMP *)&orig_c2_set_http3);
}

/* ============================================================================
 * Module 6: apsd Default-On BAA Opt-Out & Standalone PKCS#12 Client Identity
 * ============================================================================ */

static pthread_mutex_t g_apsd_mu = PTHREAD_MUTEX_INITIALIZER;
static SecIdentityRef g_apsd_identity = NULL;
static int64_t g_apsd_last_attempt_ms = 0LL;

static BOOL (*orig_aps_baa_enabled)(id, SEL);
static BOOL (*orig_aps_use_multi)(id, SEL);
static BOOL (*orig_aps_dev_id_supported)(id, SEL);
static BOOL (*orig_aps_albert_supported)(id, SEL);
static void (*orig_aps_copy_identity)(id, SEL, SecIdentityRef *);
static BOOL (*orig_aps_underlying_changed)(id, SEL);

static void
unixnu_secure_zero(void *buf, size_t len)
{
    volatile unsigned char *p = (volatile unsigned char *)buf;
    for (size_t i = 0u; i < len; i++) {
        p[i] = 0u;
    }
}

static bool
unixnu_read_private_file(const char *path, size_t min_len, size_t cap, uint8_t *buf, size_t *out_len)
{
    if (out_len != NULL) {
        *out_len = 0u;
    }
    int fd = unixnu_open_retry(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        return false;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        return false;
    }
    /* Reject group-writable, world-readable, or world-writable private-key / passphrase files. */
    if ((st.st_mode & (S_IWGRP | S_IROTH | S_IWOTH)) != 0) {
        close(fd);
        return false;
    }
    if (st.st_size < (off_t)min_len || (size_t)st.st_size > cap) {
        close(fd);
        return false;
    }
    size_t target = (size_t)st.st_size;
    size_t off = 0u;
    while (off < target) {
        ssize_t r = read(fd, buf + off, target - off);
        if (r < 0 && errno == EINTR) {
            continue;
        }
        if (r <= 0) {
            close(fd);
            return false;
        }
        off += (size_t)r;
    }
    close(fd);
    if (out_len != NULL) {
        *out_len = off;
    }
    return true;
}

static void
unixnu_apsd_load_p12_locked(void)
{
    static const char *const k_p12_paths[2] = {
        UNIXNU_AUTH_APNS_P12_PRIMARY,
        UNIXNU_AUTH_APNS_P12_FALLBACK,
    };
    static const char *const k_pass_paths[2] = {
        UNIXNU_AUTH_APNS_PASS_PRIMARY,
        UNIXNU_AUTH_APNS_PASS_FALLBACK,
    };
    uint8_t *p12_buf = (uint8_t *)malloc(UNIXNU_AUTH_APNS_P12_MAX_BYTES);
    if (p12_buf == NULL) {
        return;
    }
    size_t p12_len = 0u;
    int chosen = -1;
    for (int i = 0; i < 2; i++) {
        if (unixnu_read_private_file(k_p12_paths[i], UNIXNU_AUTH_APNS_P12_MIN_BYTES,
                                     UNIXNU_AUTH_APNS_P12_MAX_BYTES, p12_buf, &p12_len)) {
            chosen = i;
            break;
        }
    }
    if (chosen < 0) {
        unixnu_secure_zero(p12_buf, UNIXNU_AUTH_APNS_P12_MAX_BYTES);
        free(p12_buf);
        return;
    }

    char pass_buf[UNIXNU_AUTH_APNS_PASS_MAX_BYTES + 1u];
    memset(pass_buf, 0, sizeof(pass_buf));
    size_t pass_len = 0u;
    if (unixnu_read_private_file(k_pass_paths[chosen], 0u, UNIXNU_AUTH_APNS_PASS_MAX_BYTES,
                                 (uint8_t *)pass_buf, &pass_len)) {
        pass_buf[pass_len] = '\0';
        pass_buf[strcspn(pass_buf, "\r\n")] = '\0';
    }

    @autoreleasepool {
        NSData *p12Data = [NSData dataWithBytes:p12_buf length:p12_len];
        NSString *p12Pass = [NSString stringWithUTF8String:pass_buf] ?: @"";
        NSDictionary *opts = @{ (__bridge id)kSecImportExportPassphrase : p12Pass };
        CFArrayRef items = NULL;
        OSStatus st = SecPKCS12Import((__bridge CFDataRef)p12Data, (__bridge CFDictionaryRef)opts, &items);
        if (st == errSecSuccess && items != NULL) {
            CFIndex cnt = CFArrayGetCount(items);
            for (CFIndex i = 0; i < cnt; i++) {
                CFTypeRef elem = CFArrayGetValueAtIndex(items, i);
                if (elem == NULL || CFGetTypeID(elem) != CFDictionaryGetTypeID()) {
                    continue;
                }
                CFTypeRef val = CFDictionaryGetValue((CFDictionaryRef)elem, kSecImportItemIdentity);
                if (val == NULL || CFGetTypeID(val) != SecIdentityGetTypeID()) {
                    continue;
                }
                SecIdentityRef ident = (SecIdentityRef)val;
                SecCertificateRef cert = NULL;
                SecKeyRef pkey = NULL;
                OSStatus c_st = SecIdentityCopyCertificate(ident, &cert);
                OSStatus k_st = SecIdentityCopyPrivateKey(ident, &pkey);
                if (c_st == errSecSuccess && cert != NULL && k_st == errSecSuccess && pkey != NULL) {
                    g_apsd_identity = (SecIdentityRef)CFRetain(ident);
                    unixnu_log("unixnu_ios_auth[apsd]: loaded standalone P12 identity (%s)\n", k_p12_paths[chosen]);
                }
                if (cert != NULL) CFRelease(cert);
                if (pkey != NULL) CFRelease(pkey);
                if (g_apsd_identity != NULL) break;
            }
            CFRelease(items);
        }
    }

    unixnu_secure_zero(pass_buf, sizeof(pass_buf));
    unixnu_secure_zero(p12_buf, UNIXNU_AUTH_APNS_P12_MAX_BYTES);
    free(p12_buf);
}

static SecIdentityRef
unixnu_apsd_copy_identity(void)
{
    if (!g_is_apsd || g_disabled) {
        return NULL;
    }
    pthread_mutex_lock(&g_apsd_mu);
    if (g_apsd_identity != NULL) {
        SecIdentityRef out = (SecIdentityRef)CFRetain(g_apsd_identity);
        pthread_mutex_unlock(&g_apsd_mu);
        return out;
    }
    int64_t now = unixnu_monotonic_ms();
    if (g_apsd_last_attempt_ms == 0LL || (now - g_apsd_last_attempt_ms) >= UNIXNU_AUTH_RETRY_TTL_MS) {
        g_apsd_last_attempt_ms = now;
        unixnu_apsd_load_p12_locked();
    }
    SecIdentityRef out = g_apsd_identity != NULL ? (SecIdentityRef)CFRetain(g_apsd_identity) : NULL;
    pthread_mutex_unlock(&g_apsd_mu);
    return out;
}

static bool
unixnu_apsd_has_identity(void)
{
    SecIdentityRef ident = unixnu_apsd_copy_identity();
    if (ident != NULL) {
        CFRelease(ident);
        return true;
    }
    return false;
}

static BOOL
hook_aps_baa_enabled(id self, SEL _cmd)
{
    /* Default ON: non-SEP boards have no hardware BAA push identity; route apsd to Keychain/Albert/P12. */
    if (g_is_apsd && !g_disabled) return NO;
    BOOL (*fn)(id, SEL) = __atomic_load_n(&orig_aps_baa_enabled, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : NO;
}

static BOOL
hook_aps_use_multi(id self, SEL _cmd)
{
    if (g_is_apsd && !g_disabled) return NO;
    BOOL (*fn)(id, SEL) = __atomic_load_n(&orig_aps_use_multi, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : NO;
}

static BOOL
hook_aps_dev_id_supported(id self, SEL _cmd)
{
    if (g_is_apsd && !g_disabled) return NO;
    BOOL (*fn)(id, SEL) = __atomic_load_n(&orig_aps_dev_id_supported, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : NO;
}

static BOOL
hook_aps_albert_supported(id self, SEL _cmd)
{
    if (g_is_apsd && !g_disabled) return YES;
    BOOL (*fn)(id, SEL) = __atomic_load_n(&orig_aps_albert_supported, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : NO;
}

static void
hook_aps_copy_identity(id self, SEL _cmd, SecIdentityRef *outIdentity)
{
    SecIdentityRef ident = unixnu_apsd_copy_identity();
    if (ident != NULL) {
        if (outIdentity != NULL) {
            *outIdentity = ident;
        } else {
            CFRelease(ident);
        }
        return;
    }
    void (*fn)(id, SEL, SecIdentityRef *) = __atomic_load_n(&orig_aps_copy_identity, __ATOMIC_ACQUIRE);
    if (fn != NULL) {
        fn(self, _cmd, outIdentity);
    }
}

static BOOL
hook_aps_underlying_changed(id self, SEL _cmd)
{
    if (unixnu_apsd_has_identity()) return NO;
    BOOL (*fn)(id, SEL) = __atomic_load_n(&orig_aps_underlying_changed, __ATOMIC_ACQUIRE);
    return fn != NULL ? fn(self, _cmd) : NO;
}

static void
install_apsd_hooks(void)
{
    (void)unixnu_swizzle_method("APSIdentityUtilities", "baaPushIdentityEnabled", false,
                                (IMP)hook_aps_baa_enabled, (IMP *)&orig_aps_baa_enabled);
    (void)unixnu_swizzle_method("APSIdentityUtilities", "useMultiIdentityProvider", false,
                                (IMP)hook_aps_use_multi, (IMP *)&orig_aps_use_multi);
    (void)unixnu_swizzle_method("APSIdentityUtilities", "deviceIdentitySupported", false,
                                (IMP)hook_aps_dev_id_supported, (IMP *)&orig_aps_dev_id_supported);
    (void)unixnu_swizzle_method("APSIdentityUtilities", "albertIdentitySupported", false,
                                (IMP)hook_aps_albert_supported, (IMP *)&orig_aps_albert_supported);
    (void)unixnu_swizzle_method("APSKeychainClientIdentityProvider", "_copyClientIdentityFromKeychain:", false,
                                (IMP)hook_aps_copy_identity, (IMP *)&orig_aps_copy_identity);
    (void)unixnu_swizzle_method("APSKeychainClientIdentityProvider", "hasUnderlyingIdentityChanged", false,
                                (IMP)hook_aps_underlying_changed, (IMP *)&orig_aps_underlying_changed);
}

/* ============================================================================
 * Entrypoint & Lazy Framework Image Hook
 * ============================================================================ */

static pthread_mutex_t g_hook_mu = PTHREAD_MUTEX_INITIALIZER;
static int g_in_add_image = 0;

static void
unixnu_install_active_hooks(void)
{
    if (g_disabled) {
        return;
    }
    pthread_mutex_lock(&g_hook_mu);
    if (g_is_cdpd) {
        install_cdpd_hooks();
    }
    if (g_is_cloudd) {
        install_cloudd_hooks();
    }
    if (g_is_apsd) {
        install_apsd_hooks();
    }
    if (g_is_icloud_auth_client) {
        install_auth_hooks();
    }
    pthread_mutex_unlock(&g_hook_mu);
}

static void
unixnu_image_added(const struct mach_header *hdr, intptr_t slide)
{
    (void)hdr;
    (void)slide;
    if (g_disabled || __atomic_load_n(&g_in_add_image, __ATOMIC_ACQUIRE) != 0) {
        return;
    }
    unixnu_install_active_hooks();
}

__attribute__((constructor))
static void
unixnu_ios_auth_compat_init(void)
{
    const char *pn = getprogname();
    if (pn != NULL && *pn != '\0') {
        strlcpy(g_proc, pn, sizeof(g_proc));
    }
    const char *v = getenv("UNIXNU_AUTH_VERBOSE");
    g_verbose = (v != NULL && strcmp(v, "1") == 0);

    if (unixnu_check_disable_sentinel()) {
        g_disabled = true;
        return;
    }

    g_is_akd = (strcmp(g_proc, "akd") == 0);
    g_is_apsd = (strcmp(g_proc, "apsd") == 0);
    g_is_cdpd = (strcmp(g_proc, "cdpd") == 0);
    g_is_cloudd = (strcmp(g_proc, "cloudd") == 0);
    g_is_icloud_auth_client = g_is_akd || g_is_cdpd ||
                              strcmp(g_proc, "accountsd") == 0 || strcmp(g_proc, "appleaccountd") == 0 ||
                              strcmp(g_proc, "Preferences") == 0 || strcmp(g_proc, "System Settings") == 0 ||
                              strcmp(g_proc, "AppleIDSettings") == 0 || strcmp(g_proc, "AKAuthorizationRemoteViewService") == 0 ||
                              strcmp(g_proc, "AccountAuthenticationDialog") == 0 || strcmp(g_proc, "FollowUpUI") == 0 ||
                              strcmp(g_proc, "Xcode") == 0 || strcmp(g_proc, "ind") == 0 ||
                              strcmp(g_proc, "familycircled") == 0 || strcmp(g_proc, "bird") == 0 ||
                              strcmp(g_proc, "cloudphotod") == 0 || strcmp(g_proc, "syncdefaultsd") == 0 ||
                              strcmp(g_proc, "com.apple.sbd") == 0;

    g_needs_kc_compat = g_is_icloud_auth_client || g_is_apsd || g_is_cdpd || g_is_cloudd ||
                        strcmp(g_proc, "bird") == 0 ||
                        strcmp(g_proc, "cloudphotod") == 0 ||
                        strcmp(g_proc, "photolibraryd") == 0 ||
                        strcmp(g_proc, "dataaccessd") == 0 ||
                        strcmp(g_proc, "calaccessd") == 0 ||
                        strcmp(g_proc, "com.apple.sbd") == 0 ||
                        strcmp(g_proc, "ProtectedCloudKeySyncing") == 0 ||
                        strcmp(g_proc, "fileproviderd") == 0 ||
                        strcmp(g_proc, "ckdiscretionaryd") == 0 ||
                        strcmp(g_proc, "identityservicesd") == 0 ||
                        strcmp(g_proc, "nsurlsessiond") == 0 ||
                        strcmp(g_proc, "appstored") == 0 ||
                        strcmp(g_proc, "AppStore") == 0 ||
                        strcmp(g_proc, "itunesstored") == 0;

    unixnu_install_active_hooks();
    if (g_is_cdpd || g_is_cloudd || g_is_apsd || g_is_icloud_auth_client) {
        __atomic_store_n(&g_in_add_image, 1, __ATOMIC_RELEASE);
        _dyld_register_func_for_add_image(unixnu_image_added);
        __atomic_store_n(&g_in_add_image, 0, __ATOMIC_RELEASE);
    }
}


/* ============================================================================
 * IOKit IOPlatformSerialNumber interpose (for apsd / akd / AppleAccount)
 * Replaces 8-char non-Apple hardware serial (HA2HZAW2) with redwood_anisetted's
 * 10-char Apple-format synthetic serial so apsd can provision APNs cert and
 * all auth/iCloud daemons see a consistent Apple serial number.
 * ============================================================================ */
static pthread_mutex_t g_iokit_srl_mu = PTHREAD_MUTEX_INITIALIZER;
static char g_iokit_srl_cache[32] = "";
static _Thread_local int t_in_iokit_srl = 0;

static CFStringRef
unixnu_copy_aligned_serial_cf(CFAllocatorRef allocator)
{
    if (g_disabled || t_in_iokit_srl > 0) {
        return NULL;
    }
    pthread_mutex_lock(&g_iokit_srl_mu);
    if (g_iokit_srl_cache[0] != '\0') {
        CFStringRef s = CFStringCreateWithCString(allocator, g_iokit_srl_cache, kCFStringEncodingUTF8);
        pthread_mutex_unlock(&g_iokit_srl_mu);
        return s;
    }
    pthread_mutex_unlock(&g_iokit_srl_mu);

    t_in_iokit_srl++;
    char found[32] = "";
    @autoreleasepool {
        NSDictionary *hdrs = unixnu_fetch_anisette_headers();
        NSString *srl = [hdrs[@"X-Apple-I-SRL-NO"] isKindOfClass:[NSString class]] ? hdrs[@"X-Apple-I-SRL-NO"] : nil;
        if (srl.length >= 10 && srl.length < sizeof(found)) {
            strlcpy(found, srl.UTF8String, sizeof(found));
        }
    }
    t_in_iokit_srl--;

    if (found[0] != '\0') {
        pthread_mutex_lock(&g_iokit_srl_mu);
        strlcpy(g_iokit_srl_cache, found, sizeof(g_iokit_srl_cache));
        pthread_mutex_unlock(&g_iokit_srl_mu);
        return CFStringCreateWithCString(allocator, found, kCFStringEncodingUTF8);
    }
    return NULL;
}

static CFTypeRef
hook_IORegistryEntryCreateCFProperty(io_registry_entry_t entry,
                                     CFStringRef key,
                                     CFAllocatorRef allocator,
                                     IOOptionBits options)
{
    if (key != NULL && CFEqual(key, CFSTR("IOPlatformSerialNumber"))) {
        CFStringRef s = unixnu_copy_aligned_serial_cf(allocator);
        if (s != NULL) {
            return s;
        }
    }
    return IORegistryEntryCreateCFProperty(entry, key, allocator, options);
}

static CFTypeRef
hook_IORegistryEntrySearchCFProperty(io_registry_entry_t entry,
                                     const io_name_t plane,
                                     CFStringRef key,
                                     CFAllocatorRef allocator,
                                     IOOptionBits options)
{
    if (key != NULL && CFEqual(key, CFSTR("IOPlatformSerialNumber"))) {
        CFStringRef s = unixnu_copy_aligned_serial_cf(allocator);
        if (s != NULL) {
            return s;
        }
    }
    return IORegistryEntrySearchCFProperty(entry, plane, key, allocator, options);
}

#ifndef DYLD_INTERPOSE
#define DYLD_INTERPOSE(_replacement, _replacee)     __attribute__((used)) static struct { const void *replacement; const void *replacee; }     _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = {         (const void *)(unsigned long)&_replacement,         (const void *)(unsigned long)&_replacee     };
#endif

DYLD_INTERPOSE(hook_IORegistryEntryCreateCFProperty, IORegistryEntryCreateCFProperty);
DYLD_INTERPOSE(hook_IORegistryEntrySearchCFProperty, IORegistryEntrySearchCFProperty);

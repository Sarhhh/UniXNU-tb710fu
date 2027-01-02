#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <os/log.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <pthread.h>

static void tb_log(const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    os_log(OS_LOG_DEFAULT, "TB710FU_STORE[%{public}s:%d] %{public}s", getprogname(), getpid(), buf);
}

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static uint64_t g_enrolled_dsid = 0;

static void trigger_auto_enroll(uint64_t dsid, NSString *xToken, NSString *pod, NSString *storefront) {
    if (dsid == 0 || xToken.length == 0) return;
    pthread_mutex_lock(&g_mu);
    if (g_enrolled_dsid == dsid) {
        pthread_mutex_unlock(&g_mu);
        return;
    }
    g_enrolled_dsid = dsid;
    pthread_mutex_unlock(&g_mu);

    NSString *tokCopy = [xToken copy];
    NSString *podCopy = pod.length ? [pod copy] : nil;
    NSString *sfCopy = storefront.length ? [storefront copy] : nil;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSURL *url = [NSURL URLWithString:@"http://127.0.0.1:6969/v1/fairplay/auto_enroll"];
            NSMutableDictionary *payload = [@{
                @"dsid": @(dsid),
                @"x_token": tokCopy,
            } mutableCopy];
            if (podCopy.length) payload[@"pod"] = podCopy;
            if (sfCopy.length) payload[@"storefront"] = sfCopy;
            NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
            NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
            req.HTTPMethod = @"POST";
            req.HTTPBody = body;
            [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
            NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
            cfg.timeoutIntervalForRequest = 30.0;
            NSURLSession *sess = [NSURLSession sessionWithConfiguration:cfg];
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            [[sess dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
                NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
                NSString *respStr = data.length ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
                tb_log("auto_enroll dsid=%llu http=%ld err=%s resp=%.200s",
                       (unsigned long long)dsid, (long)code,
                       err ? err.localizedDescription.UTF8String : "none",
                       respStr ? respStr.UTF8String : "");
                if (code != 200 && code != 409) {
                    pthread_mutex_lock(&g_mu);
                    g_enrolled_dsid = 0;
                    pthread_mutex_unlock(&g_mu);
                }
                dispatch_semaphore_signal(sem);
            }] resume];
            dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 32LL * NSEC_PER_SEC));
            [sess invalidateAndCancel];
        }
    });
}

static void inspect_request(NSURLRequest *req) {
    if (!req) return;
    NSDictionary *hdrs = req.allHTTPHeaderFields;
    if (!hdrs.count) return;
    NSString *xtok = nil, *dsidStr = nil, *sf = nil;
    for (NSString *k in hdrs) {
        if ([k caseInsensitiveCompare:@"X-Token"] == NSOrderedSame) xtok = hdrs[k];
        else if ([k caseInsensitiveCompare:@"X-Dsid"] == NSOrderedSame) dsidStr = hdrs[k];
        else if ([k caseInsensitiveCompare:@"X-Apple-Store-Front"] == NSOrderedSame) sf = hdrs[k];
    }
    if (xtok.length > 0 && dsidStr.length > 0) {
        uint64_t dsid = strtoull(dsidStr.UTF8String, NULL, 10);
        NSString *host = req.URL.host ?: @"";
        NSString *pod = nil;
        if ([host hasPrefix:@"p"] && [host containsString:@"-"]) {
            NSRange r = [host rangeOfString:@"-"];
            if (r.location > 1 && r.location < 8) {
                pod = [host substringWithRange:NSMakeRange(1, r.location - 1)];
            }
        }
        tb_log("sniffed X-Dsid=%llu host=%s sf=%s", (unsigned long long)dsid, host.UTF8String, sf ? sf.UTF8String : "");
        trigger_auto_enroll(dsid, xtok, pod, sf);
    }
}

static id (*orig_dataTaskWithRequest)(id, SEL, NSURLRequest *);
static id hook_dataTaskWithRequest(id self, SEL _cmd, NSURLRequest *req) {
    inspect_request(req);
    return orig_dataTaskWithRequest(self, _cmd, req);
}

static id (*orig_dataTaskWithRequestCompletion)(id, SEL, NSURLRequest *, id);
static id hook_dataTaskWithRequestCompletion(id self, SEL _cmd, NSURLRequest *req, id cb) {
    inspect_request(req);
    return orig_dataTaskWithRequestCompletion(self, _cmd, req, cb);
}

static void try_active_ams_enroll(void) {
    @autoreleasepool {
        Class cls = objc_getClass("ACAccountStore");
        if (!cls) { tb_log("ACAccountStore not loaded"); return; }
        SEL sharedSel = sel_registerName("ams_sharedAccountStore");
        if (![cls respondsToSelector:sharedSel]) { tb_log("no ams_sharedAccountStore"); return; }
        id store = ((id(*)(id, SEL))objc_msgSend)(cls, sharedSel);
        if (!store) { tb_log("store nil"); return; }
        SEL actSel = sel_registerName("ams_activeiTunesAccount");
        if (![store respondsToSelector:actSel]) { tb_log("no ams_activeiTunesAccount"); return; }
        id acct = ((id(*)(id, SEL))objc_msgSend)(store, actSel);
        if (!acct) { tb_log("no active iTunes account"); return; }

        uint64_t dsid = 0;
        SEL dsidSel = sel_registerName("ams_DSID");
        if ([acct respondsToSelector:dsidSel]) {
            id d = ((id(*)(id, SEL))objc_msgSend)(acct, dsidSel);
            if ([d respondsToSelector:@selector(unsignedLongLongValue)]) dsid = [d unsignedLongLongValue];
        }
        NSString *sf = nil;
        SEL sfSel = sel_registerName("ams_storefront");
        if ([acct respondsToSelector:sfSel]) {
            sf = ((id(*)(id, SEL))objc_msgSend)(acct, sfSel);
        }
        NSString *tok = nil;
        SEL secSel = sel_registerName("ams_secureToken");
        if ([acct respondsToSelector:secSel]) {
            tok = ((id(*)(id, SEL))objc_msgSend)(acct, secSel);
        }
        if (!tok.length) {
            SEL storeSecSel = sel_registerName("ams_secureTokenForAccount:");
            if ([store respondsToSelector:storeSecSel]) {
                tok = ((id(*)(id, SEL, id))objc_msgSend)(store, storeSecSel, acct);
            }
        }
        if (!tok.length) {
            SEL tokSel = sel_registerName("ams_passwordToken");
            if ([acct respondsToSelector:tokSel]) {
                tok = ((id(*)(id, SEL))objc_msgSend)(acct, tokSel);
            }
        }
        if (!tok.length) {
            SEL credSel = sel_registerName("credential");
            if ([acct respondsToSelector:credSel]) {
                id cred = ((id(*)(id, SEL))objc_msgSend)(acct, credSel);
                SEL pwSel = sel_registerName("password");
                if (cred && [cred respondsToSelector:pwSel]) {
                    tok = ((id(*)(id, SEL))objc_msgSend)(cred, pwSel);
                }
            }
        }
        tb_log("active_ams_account dsid=%llu has_tok=%d sf=%s",
               (unsigned long long)dsid, tok.length > 0 ? 1 : 0, sf ? sf.UTF8String : "");
        if (dsid && tok.length) {
            trigger_auto_enroll(dsid, tok, nil, sf);
        }
    }
}

__attribute__((constructor)) static void tb710fu_store_init(void) {
    tb_log("loaded in %s", getprogname());
    Class sessCls = objc_getClass("NSURLSession");
    if (sessCls) {
        Method m1 = class_getInstanceMethod(sessCls, @selector(dataTaskWithRequest:));
        if (m1) orig_dataTaskWithRequest = (void *)method_setImplementation(m1, (IMP)hook_dataTaskWithRequest);
        Method m2 = class_getInstanceMethod(sessCls, @selector(dataTaskWithRequest:completionHandler:));
        if (m2) orig_dataTaskWithRequestCompletion = (void *)method_setImplementation(m2, (IMP)hook_dataTaskWithRequestCompletion);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1LL * NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        try_active_ams_enroll();
    });
}

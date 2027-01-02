#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>
#include <os/log.h>

extern int csr_check(uint32_t mask);
extern int csr_get_active_config(uint32_t *config);

static int hook_csr_check(uint32_t mask) {
    (void)mask;
    errno = EPERM;
    return -1;
}

static int hook_csr_get_active_config(uint32_t *config) {
    if (config) *config = 0;
    return 0;
}

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { const void *replacement; const void *replacee; } \
    _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&_replacement, \
        (const void *)(unsigned long)&_replacee \
    };

DYLD_INTERPOSE(hook_csr_check, csr_check)
DYLD_INTERPOSE(hook_csr_get_active_config, csr_get_active_config)

__attribute__((constructor)) static void ls_fix_init(void) {
    os_log(OS_LOG_DEFAULT, "TB710FU_LS[%{public}s:%d] csr_check/csr_get_active_config interposed", getprogname(), getpid());
}

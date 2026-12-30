// SPDX-License-Identifier: BSD-2-Clause-Patent
// TB710FU board hooks for UniXNU/AppleKeyStoreState @ 25b0619 (#13).
#include <IOKit/IODeviceTreeSupport.h>
#include <IOKit/IOLib.h>
#include <IOKit/IORegistryEntry.h>
#include <kern/clock.h>
#include <pexpert/pexpert.h>
#include <stdint.h>
#include <string.h>

#if defined(KERNEL) && !defined(NATIVE_AKS_HOST_TEST) && __has_include("NativeKeyStoreIdentityFile.h")
#include "NativeKeyStoreIdentityFile.h"
#define TB710FU_HAVE_AKS_IDENTITY_FILE 1
#endif

#if defined(KERNEL) && !defined(NATIVE_AKS_HOST_TEST) && __has_include("NativeKeyStoreKeybagFile.h")
#include "NativeKeyStoreKeybagFile.h"
#define TB710FU_HAVE_AKS_KEYBAG_FILE 1
#endif

extern "C" int proc_selfpid(void) __attribute__((weak_import));
extern "C" void proc_selfname(char *buf, int size);
extern "C" unsigned kauth_getuid(void);
#if defined(TB710FU_HAVE_AKS_IDENTITY_FILE) || defined(TB710FU_HAVE_AKS_KEYBAG_FILE)
extern "C" volatile dev_t native_owner_data_device __attribute__((weak_import));
extern "C" volatile int native_owner_data_stage __attribute__((weak_import));
extern "C" volatile int native_owner_data_status __attribute__((weak_import));
#endif
extern "C" int32_t native_aks_keybag_load_slots(const uint8_t *slot0, const uint8_t *slot1) __attribute__((weak_import));
extern "C" int tb710fu_xnu_copyin(uint64_t uaddr, void *kaddr, size_t len) __asm__("_copyin") __attribute__((weak_import));

extern "C" {
volatile uint32_t tb710fu_aks_opens = 0;
volatile uint32_t tb710fu_aks_refused = 0;
volatile uint32_t tb710fu_aks_calls = 0;
volatile uint32_t tb710fu_aks_last_sel = 0;
volatile int32_t tb710fu_aks_last_rc = 0;

void native_keyevents_open_refused(void)
{
    __atomic_fetch_add(&tb710fu_aks_refused, 1u, __ATOMIC_RELAXED);
}

bool native_aks_state_enabled(void)
{
    static int cached = -1;
    if (cached < 0) {
        unsigned v = 0;
        cached = (PE_parse_boot_argn("aks", &v, sizeof(v)) && v == 1) ? 1 : 0;
    }
    return cached == 1;
}

uint32_t native_aks_lock_state(void)
{
    static int cached = -1;
    if (cached < 0) {
        uint32_t v = 3; /* 3 = no passcode (default for macOS bring-up) */
        if (!PE_parse_boot_argn("aks-sls", &v, sizeof(v)) || v > 7) {
            v = 3;
        }
        cached = (int)v;
    }
    return (uint32_t)cached;
}

/* On macOS with aks-keybag=1 (AppleKeyStoreState #13), answer per-user bag handles
 * directly (aks-user-notfound=0) so LocalAuthentication verifies passcodes through
 * MKBVerifyACMPasswordWithContext (selector 42) instead of falling back to OD+ACM. */
int native_aks_per_user_not_found(void)
{
    static int cached = -2;
    if (cached == -2) {
        int mode = 0;
        unsigned value = 0;
        if (PE_parse_boot_argn("aks-user-notfound", &value, sizeof(value))) {
            mode = (value != 0) ? 1 : 0;
        }
        cached = mode;
    }
    return cached;
}

/* Per-user keybag handles and entries: on by default on macOS (override aks-per-user=0|1). */
int native_aks_per_user_enabled(void)
{
    static int cached = -2;
    if (cached == -2) {
        int mode = 1;
        unsigned value = 0;
        if (PE_parse_boot_argn("aks-per-user", &value, sizeof(value))) {
            mode = (value != 0) ? 1 : 0;
        }
        cached = mode;
    }
    return cached;
}

/* Soft screen-lock flag for loginwindow wake Lock Screen UI (override aks-screen-lock=0|1). */
int native_aks_soft_screen_lock(void)
{
    static int cached = -2;
    if (cached == -2) {
        int mode = 1;
        unsigned value = 0;
        if (PE_parse_boot_argn("aks-screen-lock", &value, sizeof(value))) {
            mode = (value != 0) ? 1 : 0;
        }
        cached = mode;
    }
    return cached;
}

/* Selector 43 (aks_ref_key_*): opt-in on macOS via aks-refkey=1. */
int native_aks_ref_key_enabled(void)
{
    static int cached = -2;
    if (cached == -2) {
        int mode = 0;
        unsigned value = 0;
        if (PE_parse_boot_argn("aks-refkey", &value, sizeof(value))) {
            mode = (value != 0) ? 1 : 0;
        }
        cached = mode;
    }
    return cached;
}

/* Pure-integer software keybag mode (default ON on macOS 27.3 matching UniXNU-sheng;
 * override via aks-keybag=0). */
int native_aks_keybag_enabled(void)
{
    static int cached = -2;
    if (cached == -2) {
        int mode = 1;
        unsigned value = 0;
        if (PE_parse_boot_argn("aks-keybag", &value, sizeof(value))) {
            mode = (value != 0) ? 1 : 0;
        }
        cached = mode;
    }
    return cached;
}

int native_aks_passcode_reset(void)
{
    static int cached = -2;
    if (cached == -2) {
        int mode = 0;
        unsigned value = 0;
        if (PE_parse_boot_argn("passcode-reset", &value, sizeof(value))) {
            mode = (value != 0) ? 1 : 0;
        }
        cached = mode;
    }
    return cached;
}

#ifdef TB710FU_HAVE_AKS_KEYBAG_FILE
static IOLock *volatile gKeybagLock = nullptr;
static IOLock *keybag_lock_get(void)
{
    IOLock *lk = __atomic_load_n(&gKeybagLock, __ATOMIC_ACQUIRE);
    if (!lk) {
        IOLock *created = IOLockAlloc();
        if (!created) return nullptr;
        IOLock *expected = nullptr;
        if (__atomic_compare_exchange_n(&gKeybagLock, &expected, created, false,
                                        __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            lk = created;
        } else {
            IOLockFree(created);
            lk = expected;
        }
    }
    return lk;
}

static dev_t keybag_resolve_data_device(void)
{
    static volatile dev_t gDataDev = NODEV;
    dev_t cached = __atomic_load_n(&gDataDev, __ATOMIC_ACQUIRE);
    if (cached != NODEV) return cached;
    if (&native_owner_data_device && &native_owner_data_stage && &native_owner_data_status &&
        native_owner_data_stage >= 4 && native_owner_data_status == 0 && native_owner_data_device != NODEV) {
        __atomic_store_n(&gDataDev, native_owner_data_device, __ATOMIC_RELEASE);
        return native_owner_data_device;
    }
    vnode_t vp = NULLVP;
    vfs_context_t ctx = vfs_context_kernel();
    if (vnode_lookup(unixnu::aks_keybag_file::kDefaultKeybagDir, 0, &vp, ctx) == 0 && vp != NULLVP) {
        mount_t mp = vnode_mount(vp);
        vnode_t devvp = mp ? vfs_devvp(mp) : NULLVP;
        dev_t rdev = devvp ? vnode_specrdev(devvp) : NODEV;
        if (devvp) vnode_put(devvp);
        vnode_put(vp);
        if (rdev != NODEV && rdev != 0) {
            __atomic_store_n(&gDataDev, rdev, __ATOMIC_RELEASE);
            return rdev;
        }
    }
    return NODEV;
}

void native_aks_keybag_lock(void)
{
    if (IOLock *lk = keybag_lock_get()) IOLockLock(lk);
}

void native_aks_keybag_unlock(void)
{
    if (IOLock *lk = __atomic_load_n(&gKeybagLock, __ATOMIC_ACQUIRE)) IOLockUnlock(lk);
}

int native_aks_keybag_copyin(uint64_t uaddr, void *dst, size_t len)
{
    if (!dst || len == 0) return 0;
    if (!&tb710fu_xnu_copyin) return 14; /* EFAULT */
    return tb710fu_xnu_copyin(uaddr, dst, len);
}

uint64_t native_aks_keybag_now_seconds(void)
{
    clock_sec_t sec = 0;
    clock_nsec_t nsec = 0;
    clock_get_system_nanotime(&sec, &nsec);
    return static_cast<uint64_t>(sec);
}

void *native_aks_keybag_alloc_scratch(size_t bytes)
{
    if (!bytes || bytes > (32u * 1024u * 1024u)) return nullptr;
    return IOMallocData(bytes);
}

void native_aks_keybag_free_scratch(void *ptr, size_t bytes)
{
    if (!ptr) return;
    if (bytes) {
        volatile uint8_t *p = static_cast<volatile uint8_t *>(ptr);
        for (size_t i = 0; i < bytes; ++i) p[i] = 0;
    }
    IOFreeData(ptr, bytes);
}

bool native_aks_keybag_write_slot(uint32_t slotIndex, const uint8_t slotData[4096])
{
    dev_t dev = keybag_resolve_data_device();
    if (dev == NODEV || !slotData || slotIndex > 1u) return false;
    return unixnu::aks_keybag_file::writeSlot(dev, slotIndex, slotData) == 0;
}

static void native_aks_keybag_try_load(void)
{
    static volatile uint32_t gKeybagLoaded = 0;
    if (__atomic_load_n(&gKeybagLoaded, __ATOMIC_ACQUIRE) != 0) return;
    dev_t dev = keybag_resolve_data_device();
    if (native_aks_keybag_enabled() <= 0 || !&native_aks_keybag_load_slots || dev == NODEV) return;
    uint32_t expected = 0;
    if (!__atomic_compare_exchange_n(&gKeybagLoaded, &expected, 1u, false,
                                     __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return;
    constexpr size_t kDual = unixnu::aks_keybag::kDualSlotBytes;
    uint8_t *buf = static_cast<uint8_t *>(IOMallocData(kDual));
    if (!buf) {
        __atomic_store_n(&gKeybagLoaded, 0u, __ATOMIC_RELEASE);
        return;
    }
    memset(buf, 0, kDual);
    int err = unixnu::aks_keybag_file::loadDualSlots(dev, buf);
    if (err == 0 || err == ENOENT) {
        (void)native_aks_keybag_load_slots(buf, buf + unixnu::aks_keybag::kSlotSize);
    } else {
        __atomic_store_n(&gKeybagLoaded, 2u, __ATOMIC_RELEASE);
    }
    native_aks_keybag_free_scratch(buf, kDual);
}
#endif

void native_aks_call(uint32_t selector, int32_t result)
{
    __atomic_fetch_add(&tb710fu_aks_calls, 1u, __ATOMIC_RELAXED);
    tb710fu_aks_last_sel = selector;
    tb710fu_aks_last_rc = result;
}

void native_aks_call_detail(uint32_t selector, uint32_t scalar_in_count, uint64_t scalar_in0, int32_t result)
{
    (void)selector;
    (void)scalar_in_count;
    (void)scalar_in0;
    (void)result;
}

uint32_t native_aks_caller_uid(void)
{
    return kauth_getuid();
}

int native_aks_caller_is_lastatus(void)
{
    char name[32] = {};
    proc_selfname(name, sizeof(name));
    static const char wanted[] = "lastatus";
    for (size_t i = 0; i < sizeof(wanted); ++i) {
        if (name[i] != wanted[i]) return 0;
    }
    return 1;
}

void native_aks_opened(void)
{
    __atomic_fetch_add(&tb710fu_aks_opens, 1u, __ATOMIC_RELAXED);
#ifdef TB710FU_HAVE_AKS_KEYBAG_FILE
    native_aks_keybag_try_load();
#endif
}

size_t native_aks_device_id(uint8_t *out, size_t capacity)
{
    if (!out || !capacity) {
        return 0;
    }
#ifdef TB710FU_HAVE_AKS_IDENTITY_FILE
    static uint8_t cachedFileId[unixnu::aks_identity::kIdentityBytes];
    static bool cachedFileValid = false;
    unsigned fileMode = 1; /* default read-only if identity file exists */
    (void)PE_parse_boot_argn("aks-data-identity", &fileMode, sizeof(fileMode));
    if (capacity >= unixnu::aks_identity::kIdentityBytes && fileMode >= 1u) {
        if (!cachedFileValid && &native_owner_data_device && &native_owner_data_stage && &native_owner_data_status &&
            native_owner_data_stage >= 4 && native_owner_data_status == 0 && native_owner_data_device != NODEV) {
            uint8_t loaded[unixnu::aks_identity::kIdentityBytes] = {};
            if (unixnu::aks_identity::loadOrCreateDataIdentity(native_owner_data_device, loaded, fileMode >= 2u) == 0) {
                memcpy(cachedFileId, loaded, sizeof(cachedFileId));
                cachedFileValid = true;
            }
        }
        if (cachedFileValid) {
            memcpy(out, cachedFileId, sizeof(cachedFileId));
            return sizeof(cachedFileId);
        }
    }
#endif
    uint64_t chip = 0;
    if (IORegistryEntry *chosen = IORegistryEntry::fromPath("/chosen", gIODTPlane)) {
        OSData *id = OSDynamicCast(OSData, chosen->getProperty("unique-chip-id"));
        if (id && id->getLength() >= sizeof(chip)) {
            memcpy(&chip, id->getBytesNoCopy(), sizeof(chip));
        }
        chosen->release();
    }
    if (!chip) {
        return 0;
    }
    size_t n = capacity < sizeof(chip) ? capacity : sizeof(chip);
    memcpy(out, &chip, n);
    return n;
}
}

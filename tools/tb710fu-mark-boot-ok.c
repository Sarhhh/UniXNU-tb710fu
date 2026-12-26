#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int wait_for_windowserver(int max_sec) {
    for (int i = 0; i < max_sec; i++) {
        if (system("/usr/bin/pgrep -x WindowServer >/dev/null 2>&1") == 0) return 1;
        sleep(1);
    }
    return 0;
}

int main(int argc, char **argv) {
    int now = (argc > 1 && strcmp(argv[1], "--now") == 0);
    if (!now) {
        if (!wait_for_windowserver(120)) {
            fprintf(stderr, "tb710fu-mark-boot-ok: WindowServer not up after 120s; skipping\n");
            return 1;
        }
        sleep(15);
    }
    io_iterator_t iter = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("NativeUfs"), &iter);
    if (kr != KERN_SUCCESS || !iter) {
        fprintf(stderr, "tb710fu-mark-boot-ok: NativeUfs not found (kr=0x%x)\n", kr);
        return 2;
    }
    int ok = 0;
    io_service_t svc;
    while ((svc = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        kern_return_t r = IORegistryEntrySetCFProperty(svc, CFSTR("MarkBootSuccessful"), kCFBooleanTrue);
        if (r == KERN_SUCCESS) {
            printf("tb710fu-mark-boot-ok: NativeUfs marked LUN4 boot_b successful (0x7F)\n");
            ok = 1;
        }
        IOObjectRelease(svc);
        if (ok) break;
    }
    IOObjectRelease(iter);
    if (!ok) {
        fprintf(stderr, "tb710fu-mark-boot-ok: no NativeUfs instance accepted MarkBootSuccessful\n");
        return 3;
    }
    return 0;
}

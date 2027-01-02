# TB710FU Apple Account, iCloud, Anisette & FairPlay Userland Stack

User-space compatibility libraries, loopback Anisette/FairPlay daemon, and `launchd` wiring for Apple Account sign-in, iCloud (`akd`, `apsd`, `cdpd`, `cloudd`, `accountsd`, `appleaccountd`, `bird`, `cloudphotod`, `identityservicesd`), and App Store iOS/iPadOS apps on non-SEP Lenovo TB710FU macOS 27.3 (`arm64e`, 16 KiB pages).

## Kernel Prerequisites (already on `dev`)

- `patches/xnu/platform/0052-tb710fu-csr-and-fairplay.patch`
- `patches/xnu/platform/0053-tb710fu-exec-inject.patch` (`kern.exec_inject`)
- `package/Tb710fuFairPlay/`, `package/Tb710fuAppleKeyStore/`, `package/Tb710fuMinimalACM/`, and `package/Macos27Services.cpp`

## Layout & Installed Targets

- `apple-auth-compat/ios_auth_compat.m` (+ `anisetted/unixnu_anisette_util.h`)
  - Target: `/Library/Frameworks/Tb710fuAppleAuthCompat.dylib`
  - Injected into Apple Account / iCloud / APNs / AuthKit daemons and UI helpers via `kern.exec_inject`.
  - Handles non-SEP Keychain `akpu -> cku` mapping, loopback Anisette-v3 relay (`127.0.0.1:6969`), GSA/iCloud header alignment, `cdpd`/`cloudd`/`apsd` compatibility, and `akd` APNs guards.
- `store-inject/tb710fu_store_inject.m`
  - Target: `/Library/Frameworks/Tb710fuStoreInject.dylib`
  - Injected into `appstoreagent` and `appstored`.
- `ls-fix/tb710fu_ls_fix.c`
  - Target: `/Library/Frameworks/Tb710fuLsFix.dylib`
  - Injected into `lsd`, `CoreServicesUIAgent`, and `Finder` to present stock CSR state (`csr_check` / `csr_get_active_config`).
- `anisetted/`
  - `redwood_anisetted.mm` (+ `redwood_anisette_util.h`, `apple-auth-store-v1-md.patch`) -> `/usr/local/bin/redwood_anisetted` (loopback `127.0.0.1:6969` Anisette-v3 daemon using `apple-auth` + `mbedtls`).
  - `redwood_fpdec.c/.h`, `redwood_fp_enroll.cpp/.h`, `redwood_fp_enroll_assets.h`, `redwood_fp_f2.c/.h` -> `/usr/local/bin/redwood_fpdec` (FairPlay credential registration helper for `/dev/hakios_fp`).
- `launchd/`
  - `com.redwood.anisetted.plist` -> `/Library/LaunchDaemons/com.redwood.anisetted.plist`
  - `com.tb710fu.fp-watch.plist` -> `/Library/LaunchDaemons/com.tb710fu.fp-watch.plist`
  - `tb710fu-fp-watch.sh` -> `/usr/local/bin/tb710fu-fp-watch.sh` (applies `kern.exec_inject` rules on boot, kickstarts `apsd`, and registers FairPlay app bundles with `redwood_fpdec --kernel-register`).

## Acknowledgements & Licensing

The `anisetted/` (`redwood_anisetted`, `redwood_fpdec`) and `apple-auth-compat/` modules are adapted from [nx789j-hakios-ios26](https://github.com/GIT-LINCC/nx789j-hakios-ios26) (see SPDX headers in individual source files).

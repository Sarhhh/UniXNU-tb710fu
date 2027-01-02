#!/bin/bash
# Apply kern.exec_inject rules early and keep all iOS/iPadOS App Store apps registered in /dev/hakios_fp
/usr/sbin/sysctl -w kern.exec_inject="/Library/Frameworks/Tb710fuStoreInject.dylib appstoreagent appstored; /Library/Frameworks/Tb710fuLsFix.dylib lsd CoreServicesUIAgent Finder; /Library/Frameworks/Tb710fuAppleAuthCompat.dylib akd apsd cdpd cloudd accountsd appleaccountd bird cloudphotod identityservicesd AppleIDSettings AKAuthorizationRemoteViewService AccountAuthenticationDialog FollowUpUI Xcode" >/dev/null 2>&1 || true

# Restart early-boot daemons once so they pick up kern.exec_inject
/bin/launchctl kickstart -k system/com.apple.apsd >/dev/null 2>&1 || true

register_all() {
    [ -d /private/var/hakios/fairplay ] || return 0
    for app in /Applications/*.app/Wrapper/*.app /private/var/folders/*/*/X/*/d/Wrapper/*.app; do
        [ -d "$app/SC_Info" ] || continue
        /usr/local/bin/redwood_fpdec --cred-dir /private/var/hakios/fairplay --bundle "$app" --kernel-register >/dev/null 2>&1 || true
    done
}

# Initial pass
register_all

# Lightweight watch: re-scan only when /Applications or /private/var/folders/*/*/X directory mtime changes
last_sig=""
while true; do
    sig=$(stat -f "%m" /Applications /private/var/folders/*/*/X /private/var/hakios/fairplay 2>/dev/null | tr '\n' ':')
    if [ "$sig" != "$last_sig" ]; then
        last_sig="$sig"
        register_all
    fi
    sleep 15
done

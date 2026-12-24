#!/bin/zsh -f
# Builds mass-kill-guard and installs it as a service that starts with the Mac.
#
#   ./install.sh                     Install, or update an earlier version. Settings and log stay.
#   ./install.sh --uninstall         Remove the service and everything it has written.
#   ./install.sh --program <path>    Install this program instead of building one.
#
# Run it as yourself. It asks for your password before it changes the system.
#
# The program is signed ad hoc with the Endpoint Security entitlement, which only works while System
# Integrity Protection is turned off.

set -eu
directory=${0:A:h}
package=$directory/MassKillGuardPackage
label=local.mass-kill-guard
program=/Library/PrivilegedHelperTools/$label
service=/Library/LaunchDaemons/$label.plist
link=/usr/local/bin/mass-kill-guard
data=(/var/db/mass-kill-guard "/Library/Application Support/MassKillGuard" /Library/Logs/MassKillGuard)

source= uninstalls=false
while (( $# )); do
    case $1 in
        --uninstall) uninstalls=true; shift ;;
        --program) source=${2:?--program needs a path}; shift 2 ;;
        *) print -u2 "unknown option: $1"; exit 64 ;;
    esac
done

stopService() {
    sudo launchctl bootout system/$label 2> /dev/null || true
    # It returns before the service is gone, and a new one cannot start until then.
    for attempt in {1..50}; do sudo launchctl print system/$label > /dev/null 2>&1 || return 0; sleep 0.1; done
}

isSafe() { # <directory>
    [[ $(stat -f %u $1) == 0 && -z $(find $1 -maxdepth 0 -perm +022 ! -perm -1000) ]]
}

if $uninstalls; then
    stopService
    sudo rm -rf $program $service $link $data
    print "removed mass-kill-guard"
    exit 0
fi

if [[ $(csrutil status) != *disabled* ]]; then
    print -u2 "System Integrity Protection is on, so macOS would not run this program."
    exit 1
fi

if [[ -d ${program:h} ]] && ! isSafe ${program:h}; then
    print -u2 "others can write to ${program:h}, so the service would not be safe there"
    exit 1
fi

staging=$(mktemp -d)
trap 'rm -r $staging' EXIT
if [[ -z $source ]]; then
    swift build --package-path $package --configuration release --product mass-kill-guard
    source=$(swift build --package-path $package --configuration release --show-bin-path)/mass-kill-guard
fi
cp $source $staging/mass-kill-guard
plutil -create xml1 $staging/entitlements.plist
plutil -insert 'com\.apple\.developer\.endpoint-security\.client' -bool true $staging/entitlements.plist
codesign --force --sign - --identifier $label --entitlements $staging/entitlements.plist $staging/mass-kill-guard

stopService
# Whoever can write to a program that root runs is root, so all of this belongs to root.
for needed in ${program:h} ${link:h} /Library/Logs/MassKillGuard; do
    # Leaves a directory that exists the way it is.
    [[ -d $needed ]] || sudo install -d -o root -g wheel -m 755 $needed
done
sudo install -S -o root -g wheel -m 755 $staging/mass-kill-guard $program
sudo install -S -o root -g wheel -m 644 $directory/$label.plist $service
# Whoever can write there could put another program in its place, and wait for somebody to run it
# with sudo.
if isSafe ${link:h}; then
    sudo ln -sfh $program $link
else
    print "others can write to ${link:h}, so there is no link; run $program instead"
fi
sudo launchctl bootstrap system $service

for attempt in {1..50}; do $program status > /dev/null 2>&1 && break; sleep 0.2; done
$program status || { print -u2 "it does not run; see /Library/Logs/MassKillGuard/daemon.log"; exit 1; }

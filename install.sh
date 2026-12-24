#!/bin/zsh -f
# Builds MassKillGuard and installs it: the app with its system extension, and the command line.
#
#   ./install.sh                       Install, or update an earlier version. Settings and log stay.
#   ./install.sh --uninstall           Remove everything, once the extension is gone.
#   ./install.sh --build-only <path>   Only build, and put what is needed to install into a directory.
#   ./install.sh --products <path>     Install what --build-only has made, maybe on another Mac.
#
#   --scratch-path <path>              Where SwiftPM builds the command line.
#   --derived-data-path <path>         Where Xcode builds the app.
#
# Run it as yourself while you are logged in at the screen. It asks for your password before it
# changes the system. The first time, macOS wants you to allow the extension in System Settings;
# this waits for you and tells where.
#
# Everything is signed ad hoc with restricted entitlements, which only works while System Integrity
# Protection is turned off.
#
# The version is the time of the build in UTC, to the minute. macOS only replaces an extension by
# one with another version, so two different builds of the same minute cannot replace each other. This
# script waits for the next minute when it builds, and refuses to install such a build.

set -eu
directory=${0:A:h}
package=$directory/MassKillGuardPackage
label=local.mass-kill-guard
program=/Library/PrivilegedHelperTools/$label
link=/usr/local/bin/mass-kill-guard
application=/Applications/MassKillGuard.app
applicationIdentifier=com.JH.MassKillGuard
extension=com.JH.MassKillGuard.Extension
extensionWithinApplication=Contents/Library/SystemExtensions/$extension.systemextension
# Of the first version, which ran as a service of launchd.
service=/Library/LaunchDaemons/$label.plist
data=(/var/db/mass-kill-guard "/Library/Application Support/MassKillGuard" /Library/Logs/MassKillGuard)
# How many seconds the user has to allow the extension.
approvalTime=600

products= buildDirectory= uninstalls=false
scratchPath=$package/.build derivedDataPath=$directory/.build/DerivedData
while (( $# )); do
    case $1 in
        --uninstall) uninstalls=true; shift ;;
        --build-only) buildDirectory=${2:?--build-only needs a path}; shift 2 ;;
        --products) products=${2:?--products needs a path}; shift 2 ;;
        --scratch-path) scratchPath=${2:?--scratch-path needs a path}; shift 2 ;;
        --derived-data-path) derivedDataPath=${2:?--derived-data-path needs a path}; shift 2 ;;
        *) print -u2 "unknown option: $1"; exit 64 ;;
    esac
done

fail() { print -u2 -- "$1"; exit 1; }

# MARK: - What there is

versionOf() { # <bundle>
    plutil -extract CFBundleVersion raw $1/Contents/Info.plist 2> /dev/null || true
}

identifierOf() { # <bundle>
    plutil -extract CFBundleIdentifier raw $1/Contents/Info.plist 2> /dev/null || true
}

codeHashOf() { # <bundle>
    codesign --display --verbose=4 $1 2>&1 | sed -n 's/^CDHash=//p' || true
}

# One line for each copy of the extension that the system knows:
#   *  *  -  com.JH.MassKillGuard.Extension (1.0/2026.1224.2105)  MassKillGuard  [activated enabled]
extensionList() {
    systemextensionsctl list 2> /dev/null | grep -F "$extension (" || true
}

activeVersion() {
    extensionList | sed -nE 's|.*\([^/)]*/([^)]*)\).*\[activated enabled\].*|\1|p' | sort -V | tail -1
}

extensionRuns() {
    # Its workers have an argument, so they do not count.
    pgrep -f "^/Library/SystemExtensions/[^ ]*/$extension\$" > /dev/null
}

isSafe() { # <directory>
    [[ ! -L $1 && $(stat -f %u $1) == 0 && -z $(find $1 -maxdepth 0 -perm +022 ! -perm -1000) ]]
}

# MARK: - Changing the system

stopService() {
    sudo launchctl bootout system/$label 2> /dev/null || true
    # It returns before the service is gone, and a new one cannot start until then.
    for attempt in {1..50}; do sudo launchctl print system/$label > /dev/null 2>&1 || return 0; sleep 0.1; done
}

quitApplication() {
    local pattern="^$application/Contents/MacOS/MassKillGuard( |\$)"
    # It has nothing to save, and the extension works without it.
    sudo pkill -f $pattern || return 0
    for attempt in {1..50}; do pgrep -f $pattern > /dev/null || return 0; sleep 0.1; done
}

checkApplicationIsOurs() {
    [[ ! -e $application || $(identifierOf $application) == $applicationIdentifier ]] \
        || fail "$application is something else, so it stays, and nothing was changed"
}

# Puts the app in its place in one step, so that there is never half an app. Everybody who
# administers the Mac can write to /Applications, so it is made ready where only root can.
placeApplication() { # <app>
    local holder isPlaced=true
    holder=$(sudo mktemp -d /private/var/db/mass-kill-guard-installation.XXXXXX)
    if [[ $(stat -f %d $holder) != $(stat -f %d ${application:h}) ]] \
        || ! sudo ditto --noacl --noqtn $1 $holder/new.app \
        || ! sudo chown -R root:wheel $holder/new.app || ! sudo chmod -R u+rwX,go+rX,go-w $holder/new.app; then
        sudo rm -rf $holder
        fail "the app could not be copied, so the one before stays"
    fi
    # Nobody should interrupt this between the two steps.
    trap '' INT TERM HUP
    if [[ -e $application || -L $application ]]; then
        sudo mv $application $holder/old.app || { sudo rm -rf $holder/new.app; sudo rmdir $holder; fail "$application cannot be replaced"; }
    fi
    # `mv -n` succeeds although it has done nothing.
    if ! sudo mv -n $holder/new.app $application || sudo test -e $holder/new.app; then
        isPlaced=false
        if sudo test -e $holder/old.app && ! sudo mv -n $holder/old.app $application; then
            fail "$application could not be replaced; the one before is at $holder/old.app"
        fi
    fi
    sudo rm -rf $holder
    trap - INT TERM HUP
    # Somebody could have put a directory there at the last moment.
    $isPlaced && isSafe $application && [[ $(versionOf $application) == $version ]] \
        || fail "$application could not be replaced"
}

# MARK: - Building

currentVersion() {
    local parts=($(date -u '+%Y %m%d %H%M'))
    print $parts[1].$((10#$parts[2])).$((10#$parts[3]))
}

build() { # <directory for the products>
    local queue=() built
    # `queued-build` serializes builds on the machines that have it.
    (( $+commands[queued-build] )) && queue=(queued-build nice)
    if [[ $(currentVersion) == $(versionOf $application) ]]; then
        print "waiting for the next minute, because the version is the time"
        while [[ $(currentVersion) == $(versionOf $application) ]]; do sleep 1; done
    fi
    $queue xcodebuild -project $directory/MassKillGuard.xcodeproj -scheme MassKillGuard -configuration Release \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath $derivedDataPath -skipMacroValidation -quiet \
        CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES CURRENT_PROJECT_VERSION=$(currentVersion) build
    $queue swift build --package-path $package --scratch-path $scratchPath --configuration release --product mass-kill-guard
    built=$(swift build --package-path $package --scratch-path $scratchPath --configuration release --show-bin-path)
    mkdir -p $1
    rm -rf $1/MassKillGuard.app
    ditto $derivedDataPath/Build/Products/Release/MassKillGuard.app $1/MassKillGuard.app
    cp $built/mass-kill-guard $directory/MassKillGuard/MassKillGuard.entitlements \
        $directory/MassKillGuardExtension/MassKillGuardExtension.entitlements $1/
}

if [[ -n $buildDirectory ]]; then
    build ${buildDirectory:A}
    print "built $(versionOf ${buildDirectory:A}/MassKillGuard.app) in ${buildDirectory:A}"
    exit 0
fi

# MARK: - Uninstalling

if $uninstalls; then
    # Without the app nobody could remove the extension any more, and it would go on.
    if [[ $(extensionList) == *'[activated'* ]] || extensionRuns; then
        print -u2 "The system extension is still there, so nothing was removed. Remove it first, while you are"
        print -u2 "logged in at the screen, and restart the Mac if it says so:"
        print -u2 "    $application/Contents/MacOS/MassKillGuard --deactivate"
        exit 1
    fi
    checkApplicationIsOurs
    stopService
    quitApplication
    sudo rm -rf $application $program $service $link $data
    sudo security authorizationdb remove com.JH.MassKillGuard.change 2> /dev/null || true
    print "removed MassKillGuard"
    exit 0
fi

# MARK: - Installing

[[ $(csrutil status) == *disabled* ]] || fail "System Integrity Protection is on, so macOS would not run this program."
if [[ -d ${program:h} ]] && ! isSafe ${program:h}; then
    fail "others can write to ${program:h}, so the program would not be safe there"
fi
checkApplicationIsOurs

staging=$(mktemp -d)
trap 'rm -rf $staging' EXIT
if [[ -z $products ]]; then
    products=$staging/products
    build $products
fi
for needed in MassKillGuard.app/$extensionWithinApplication mass-kill-guard MassKillGuard.entitlements MassKillGuardExtension.entitlements; do
    [[ -e $products/$needed ]] || fail "$products has no $needed"
done

# From the inside out, because each signature covers what is within.
ditto $products/MassKillGuard.app $staging/MassKillGuard.app
cp $products/mass-kill-guard $staging/mass-kill-guard
for library in $staging/MassKillGuard.app/Contents/Frameworks/*(N); do codesign --force --sign - $library; done
codesign --force --sign - --entitlements $products/MassKillGuardExtension.entitlements \
    $staging/MassKillGuard.app/$extensionWithinApplication
codesign --force --sign - --entitlements $products/MassKillGuard.entitlements $staging/MassKillGuard.app
codesign --force --sign - --identifier $label --entitlements $products/MassKillGuardExtension.entitlements $staging/mass-kill-guard
codesign --verify --strict --deep $staging/MassKillGuard.app

version=$(versionOf $staging/MassKillGuard.app)
[[ -n $version && $version == $(versionOf $staging/MassKillGuard.app/$extensionWithinApplication) ]] \
    || fail "the app and its extension have different versions"
# Everything that would keep the new extension from taking over shows before anything is changed.
active=$(activeVersion)
if [[ -n $active && $(print -l $active $version | sort -V | tail -1) != $version ]]; then
    fail "version $active is installed, which is newer than $version, so nothing was changed"
fi
for installed in /Library/SystemExtensions/*/$extension.systemextension(N); do
    [[ $active == $version && $(versionOf $installed) == $version ]] || continue
    installedHash=$(codeHashOf $installed)
    if [[ -n $installedHash && $installedHash != $(codeHashOf $staging/MassKillGuard.app/$extensionWithinApplication) ]]; then
        fail "another build of the same minute ($version) is installed, and macOS would keep it. Build again."
    fi
done

# Whoever can write to a program that root runs is root, so all of this belongs to root.
for needed in ${program:h} ${link:h}; do
    # Leaves a directory that exists the way it is.
    [[ -d $needed ]] || sudo install -d -o root -g wheel -m 755 $needed
done
placeApplication $staging/MassKillGuard.app
# From here on nothing guards this Mac until the extension is active, unless there is an earlier one.
stopService
sudo rm -f $service
sudo install -S -o root -g wheel -m 755 $staging/mass-kill-guard $program
# Whoever can write there could put another program in its place, and wait for somebody to run it
# with sudo.
if isSafe ${link:h}; then
    sudo ln -sfh $program $link
else
    print "others can write to ${link:h}, so there is no link; run $program instead"
fi

# MARK: - Activating the extension

failActivation() {
    print -u2 -- "$1"
    print -u2 "What the app and the extension say about it:"
    sudo /usr/bin/log show --last 5m --style compact --predicate 'subsystem == "local.mass-kill-guard"' >&2 || true
    exit 1
}

# Only the app can ask the system for the extension, and it has to run where the user is logged in.
# This also works through ssh.
quitApplication
user=$(stat -f %Su /dev/console)
if [[ $user == root ]]; then
    fail "MassKillGuard is installed, but nobody is logged in. Log in and open $application to activate it."
fi
isOpen=false
for attempt in {1..5}; do
    if sudo launchctl asuser $(id -u $user) sudo -n -u $user /usr/bin/open $application; then isOpen=true; break; fi
    sleep 1
done
$isOpen || fail "MassKillGuard is installed, but it could not be opened. Open $application to activate it."

SECONDS=0 isAnnounced=false
while true; do
    states=$(extensionList | grep -F "/$version)" || true)
    if [[ $states == *'[activated enabled]'* ]]; then
        break
    elif [[ $states == *'[activated waiting for user]'* || $states == *'[activated disabled]'* ]]; then
        if ! $isAnnounced; then
            print "Allow the extension now, on the screen of this Mac: open System Settings > General > Login Items &"
            print "Extensions > Endpoint Security Extensions and turn on MassKillGuard. Until then it stops nothing."
            isAnnounced=true
        fi
        (( SECONDS < approvalTime )) \
            || fail "Nobody has allowed the extension within $((approvalTime / 60)) minutes. It starts as soon as somebody does."
    elif (( SECONDS > 60 )); then
        failActivation "The system has not taken version $version of the extension."
    fi
    sleep 1
done
for attempt in {1..150}; do
    if $program status > /dev/null 2>&1 && extensionRuns; then
        print "MassKillGuard $version is installed"
        $program status
        exit 0
    fi
    sleep 0.2
done
failActivation "The extension is active but does not work."

#!/bin/zsh -f
# Installs the app with its system extension and the command line in a macOS virtual machine, uses
# them, updates them, and restarts the machine if asked.
#
#   check-installation.zsh <user@host> [options]
#
#   --restart                    Also log out and restart the virtual machine.
#   --scratch-path <path>        Where SwiftPM builds.
#   --derived-data-path <path>   Where Xcode builds.
#
# Needs the same virtual machine as run-virtual-machine-checks.zsh, and its user logged in at the
# screen. The first time, somebody has to allow the extension there: the script says so and waits for
# ten minutes. After that macOS remembers it, also for later versions.
#
# The extension stays installed at the end, because removing it needs a password at the screen.
#
# Exit status: 0 when all went well.

set -u
label=local.mass-kill-guard
program=/Library/PrivilegedHelperTools/$label
service=/Library/LaunchDaemons/$label.plist
application=/Applications/MassKillGuard.app
extension=com.JH.MassKillGuard.Extension
settings="/Library/Application Support/MassKillGuard/Configuration.json"
log=/Library/Logs/MassKillGuard/events.jsonl
remoteDirectory=mass-kill-guard-installation

result=0
expect() { # <description> <command> [<argument> ...]
    local description=$1 output; shift
    if output=$("$@" 2>&1); then
        print "PASS  $description"
    else
        print "FAIL  $description"
        print -r -- $output | tail -8 | sed 's/^/      /'
        result=1
    fi
}

# MARK: - What runs in the virtual machine

# This file is sent there and called with --inside, the name of a stage and its arguments.

extensionLines() { systemextensionsctl list 2> /dev/null | grep -F "$extension ("; }
isActive() { extensionLines | grep -F "/$1)" | grep -qF '[activated enabled]'; } # <version>
isEnforcing() { mass-kill-guard status | grep -q "signals: enforcing"; }
# The extension without its workers, which have an argument.
extensionProcess() { pgrep -f "^/Library/SystemExtensions/[^ ]*/$extension\$"; }
serviceIsKnown() { sudo launchctl print system/$label > /dev/null 2>&1; }
stoppedCount() { cat $log.1 $log 2> /dev/null | grep -c '"outcome":"stopped"'; }
stopsMassKill() { sudo ./mass-kill-guard-checks --installed 'a pkill that hits six programs'; }

serviceIsGone() { ! serviceIsKnown && [[ ! -e $service ]]; }
filesAreKept() { isEnforcing && grep -qF "$(< marker)" $log; }

becomesActive() { # <version>
    for attempt in {1..60}; do isActive $1 && isEnforcing && return 0; sleep 1; done
    extensionLines; mass-kill-guard status
    return 1
}

othersCannotChangeIt() {
    local found
    # Nothing of this may work without sudo.
    for place in $application/x $application/Contents/MacOS/MassKillGuard $application/Contents/Library/SystemExtensions/x $program ${program:h}/x; do
        if ( print -n >> $place ) 2> /dev/null; then print "could write to $place"; return 1; fi
    done
    if mv $application $HOME/ 2> /dev/null; then print "could move the app"; return 1; fi
    found=$(find $application $program ! -type l \( ! -user root -o -perm +022 \))
    [[ -z $found ]] || { print -r -- $found; return 1; }
}

comesBack() {
    local earlier=$(extensionProcess) now
    [[ -n $earlier ]] || { print "the extension does not run"; return 1; }
    sudo kill -KILL $earlier
    for attempt in {1..60}; do
        now=$(extensionProcess)
        [[ -n $now && $now != $earlier ]] && mass-kill-guard status && return 0
        sleep 1
    done
    print "no new process within 60 seconds"
    return 1
}

updatesWithoutAsking() { # <products>
    ./install.sh --products $1 > update.log 2>&1 || { cat update.log; return 1; }
    if grep -q "Allow the extension" update.log; then cat update.log; return 1; fi
}

olderIsRefused() { # <products> <version that stays>
    if ./install.sh --products $1; then print "it was installed"; return 1; fi
    isActive $2 && [[ $(plutil -extract CFBundleVersion raw $application/Contents/Info.plist) == $2 ]]
}

logsOut() {
    # The machine logs in again by itself, so a new Finder tells that somebody was logged out.
    local earlier=$(pgrep -x Finder) now
    sudo launchctl asuser $(id -u) sudo -n -u $(whoami) launchctl reboot logout
    for attempt in {1..40}; do
        now=$(pgrep -x Finder)
        [[ -n $now && $now != $earlier ]] && return 0
        sleep 1
    done
    print "nobody was logged out, or not in again"
    return 1
}

nothingWasStopped() {
    local before=$(< stopped-count) now=$(stoppedCount)
    [[ $now == $before ]] || { print "$((now - before)) more:"; tail -$((now - before)) $log; return 1; }
}

# The first version was a service of launchd with the command line as its program.
stage-prepare() {
    [[ -e $settings ]] && cp $settings earlier-settings.json
    cp first/mass-kill-guard earlier-program
    codesign --force --sign - --entitlements first/MassKillGuardExtension.entitlements earlier-program 2> /dev/null || return 1
    sudo launchctl bootout system/$label 2> /dev/null
    for attempt in {1..50}; do serviceIsKnown || break; sleep 0.1; done
    for needed in ${program:h} /usr/local/bin ${log:h}; do [[ -d $needed ]] || sudo install -d -o root -g wheel -m 755 $needed; done
    sudo install -S -o root -g wheel -m 755 earlier-program $program
    sudo install -S -o root -g wheel -m 644 local.mass-kill-guard.plist $service
    sudo ln -sfh $program /usr/local/bin/mass-kill-guard
    sudo launchctl bootstrap system $service
    sudo $program enforce > /dev/null
    print "{\"marker\":\"$(uuidgen)\"}" > marker
    sudo tee -a $log < marker > /dev/null
    if [[ -n $(extensionProcess) ]]; then
        print "SKIP  the earlier service works: the extension is there already, so the service only is registered"
        expect 'the earlier service is registered' serviceIsKnown
    else
        for attempt in {1..50}; do $program status > /dev/null && break; sleep 0.2; done
        expect 'the earlier service works' isEnforcing
    fi
}

stage-first() { # <version>
    expect "version $1 of the extension is active" becomesActive $1
    expect 'the earlier service is gone' serviceIsGone
    expect 'its settings and its log are still there' filesAreKept
    expect 'an ordinary user can change neither the app nor the command line' othersCannotChangeIt
    expect 'a mass kill is stopped' stopsMassKill
    expect 'an extension that is killed comes back' comesBack
    expect 'a mass kill is stopped after that' stopsMassKill
}

stage-update() { # <first version> <second version>
    expect 'a newer version is installed without asking anybody' updatesWithoutAsking second
    expect "version $2 of the extension is active" becomesActive $2
    expect 'the settings and the log are still there' filesAreKept
    expect 'the same version can be installed again' updatesWithoutAsking second
    expect "version $2 is still active" becomesActive $2
    expect 'an older version is refused, and nothing changes' olderIsRefused first $2
}

stage-logout() {
    stoppedCount > stopped-count
    expect 'logging out works while signals are stopped' logsOut
}

stage-restarted() { # <version>
    expect 'the extension runs after a restart, with its settings' becomesActive $1
    expect 'nothing was stopped by logging out and restarting' nothingWasStopped
    expect 'a mass kill is stopped after the restart' stopsMassKill
}

stage-finish() {
    if [[ -e earlier-settings.json ]]; then
        sudo install -S -o root -g wheel -m 644 earlier-settings.json $settings
    elif [[ -e marker ]]; then
        sudo rm -f $settings
    fi
    cd && sudo rm -rf $remoteDirectory
}

if [[ ${1:-} == --inside ]]; then
    path=(/usr/local/bin $path)
    cd ${0:A:h} || exit 1
    stage-$2 "${@:3}" || result=1
    exit $result
fi

# MARK: - What runs on this Mac

repositoryDirectory=${0:A:h:h}
packageDirectory=$repositoryDirectory/MassKillGuardPackage
usage="usage: check-installation.zsh <user@host> [--restart] [--scratch-path <path>] [--derived-data-path <path>]"
host=${1:?$usage}; shift
restarts=false scratchPath=$packageDirectory/.build derivedDataPath=$repositoryDirectory/.build/DerivedData
while (( $# )); do
    case $1 in
        --restart) restarts=true; shift ;;
        --scratch-path) scratchPath=${2:?$usage}; shift 2 ;;
        --derived-data-path) derivedDataPath=${2:?$usage}; shift 2 ;;
        *) print -u2 "unknown option: $1"; exit 64 ;;
    esac
done
connection=(-o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=15)
inside() { # <stage> [<argument> ...]
    ssh $connection $host "$remoteDirectory/check-installation.zsh --inside $*" || result=1
}

# Before the build, so that nobody waits for nothing.
facts=$(ssh $connection $host 'sysctl -n kern.hv_vmm_present; csrutil status | grep -q disabled && print 1 || print 0; [[ $(stat -f %Su /dev/console) == $(whoami) ]] && print 1 || print 0; sudo -n true && print 1') \
    || { print -u2 "cannot use $host"; exit 1; }
[[ $facts == $'1\n1\n1\n1' ]] || {
    print -u2 "$host has to be a virtual machine without System Integrity Protection, with its user logged in at the screen and sudo without a password"
    exit 1
}

staging=$(mktemp -d ${TMPDIR:-/tmp}/mass-kill-guard.XXXXXX)
wasSent=false
cleanUp() {
    $wasSent && ssh $connection $host "$remoteDirectory/check-installation.zsh --inside finish" > /dev/null 2>&1
    rm -r $staging
}
trap cleanUp EXIT
trap 'exit 1' INT TERM HUP

payload=$staging/payload
mkdir $payload
$repositoryDirectory/install.sh --build-only $payload/first --scratch-path $scratchPath --derived-data-path $derivedDataPath \
    > $staging/build.log 2>&1 || { tail -30 $staging/build.log; exit 1; }
queue=()
(( $+commands[queued-build] )) && queue=(queued-build nice)
$queue swift build --package-path $packageDirectory --scratch-path $scratchPath --configuration release --product mass-kill-guard-checks \
    > $staging/build.log 2>&1 || { tail -30 $staging/build.log; exit 1; }
cp $(swift build --package-path $packageDirectory --scratch-path $scratchPath --configuration release --show-bin-path)/mass-kill-guard-checks $payload/
cp $repositoryDirectory/{install.sh,local.mass-kill-guard.plist} ${0:A} $payload/

# An update is the same app with a version that is one minute newer. It is signed where it is installed.
firstVersion=$(plutil -extract CFBundleVersion raw $payload/first/MassKillGuard.app/Contents/Info.plist) || exit 1
secondVersion=${firstVersion%.*}.$((${firstVersion##*.} + 1))
cp -R $payload/first $payload/second
for information in $payload/second/MassKillGuard.app/Contents{,/Library/SystemExtensions/$extension.systemextension/Contents}/Info.plist; do
    plutil -replace CFBundleVersion -string $secondVersion $information || exit 1
done

ssh $connection $host "sudo rm -rf $remoteDirectory && mkdir $remoteDirectory" || exit 1
tar -C $payload -cf - . | ssh $connection $host "tar -xf - -C $remoteDirectory" || exit 1
wasSent=true

inside prepare
# Its output is shown while it runs, because it may tell somebody to do something.
print "installing version $firstVersion; watch the screen of the virtual machine if it asks for something"
if ssh $connection $host "cd $remoteDirectory && ./install.sh --products first"; then
    print "PASS  installing"
else
    print "FAIL  installing"
    exit 1
fi
inside first $firstVersion
inside update $firstVersion $secondVersion
if $restarts; then
    inside logout
    session=$(ssh $connection $host 'sysctl -n kern.bootsessionuuid')
    ssh $connection $host 'sudo shutdown -r now' > /dev/null 2>&1
    for attempt in {1..90}; do
        current=$(ssh $connection $host 'sysctl -n kern.bootsessionuuid' 2> /dev/null) && [[ -n $current && $current != $session ]] && break
        sleep 2
    done
    if [[ -n $current && $current != $session ]]; then
        inside restarted $secondVersion
    else
        print "FAIL  the virtual machine did not restart within three minutes"
        result=1
    fi
fi
exit $result

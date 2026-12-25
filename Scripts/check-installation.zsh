#!/bin/zsh -f
# Installs the app with its system extension and the command line in a macOS virtual machine, uses
# them, updates them, and restarts the machine if asked. Or uninstalls what is installed there.
#
#   check-installation.zsh <user@host> [options]
#
#   --restart                    Also log out and restart the virtual machine.
#   --uninstall                  Only uninstall, and check that nothing is left. Builds nothing.
#   --scratch-path <path>        Where SwiftPM builds.
#   --derived-data-path <path>   Where Xcode builds.
#
# Needs the same virtual machine as run-virtual-machine-checks.zsh, and its user logged in at the
# screen. The first time, somebody has to allow the extension there: the script says so and waits for
# ten minutes. After that macOS remembers it, also for later versions.
#
# The extension stays installed at the end, because removing it needs a password at the screen. With
# --uninstall somebody has to enter that: the script says when, and waits for ten minutes. Before
# that it checks by itself that nothing is removed when the password dialog is closed. The version
# that is installed has to be one of the same sources. Its settings and its log are gone afterwards.
#
# Exit status: 0 when all went well.

set -u
label=local.mass-kill-guard
program=/Library/PrivilegedHelperTools/$label
service=/Library/LaunchDaemons/$label.plist
link=/usr/local/bin/mass-kill-guard
application=/Applications/MassKillGuard.app
applicationIdentifier=com.JH.MassKillGuard
preferences=Library/Preferences/$applicationIdentifier.plist
right=com.JH.MassKillGuard.change
extension=com.JH.MassKillGuard.Extension
settings="/Library/Application Support/MassKillGuard/Configuration.json"
log=/Library/Logs/MassKillGuard/events.jsonl
data=(/var/db/mass-kill-guard ${settings:h} ${log:h})
remoteDirectory=mass-kill-guard-installation
# How many seconds somebody has to enter the password.
passwordTime=600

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
registerEarlierService() {
    local file=earlier-service.plist
    plutil -create xml1 $file
    plutil -insert Label -string $label $file
    plutil -insert ProgramArguments -json "[\"$program\", \"daemon\"]" $file
    plutil -insert RunAtLoad -bool true $file
    plutil -insert KeepAlive -bool true $file
    plutil -insert ProcessType -string Interactive $file
    plutil -insert StandardOutPath -string ${log:h}/daemon.log $file
    plutil -insert StandardErrorPath -string ${log:h}/daemon.log $file
    sudo install -S -o root -g wheel -m 644 $file $service
    sudo launchctl bootstrap system $service
}

removeEarlierService() {
    sudo launchctl bootout system/$label 2> /dev/null
    for attempt in {1..50}; do serviceIsKnown || break; sleep 0.1; done
    sudo rm -f $service
}

stage-prepare() {
    [[ -e $settings ]] && cp $settings earlier-settings.json
    cp first/mass-kill-guard earlier-program
    codesign --force --sign - --entitlements first/MassKillGuardExtension.entitlements earlier-program 2> /dev/null || return 1
    removeEarlierService
    for needed in ${program:h} /usr/local/bin ${log:h}; do [[ -d $needed ]] || sudo install -d -o root -g wheel -m 755 $needed; done
    sudo install -S -o root -g wheel -m 755 earlier-program $program
    sudo ln -sfh $program $link
    registerEarlierService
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

# MARK: - Uninstalling there

extensionIsInstalled() { [[ $(extensionLines) == *'[activated'* || -n $(extensionProcess) ]]; }

# As the user at the screen, who is also the one of this connection.
askApp() { # <argument of the app> ...
    sudo launchctl asuser $(id -u) sudo -n -u $(whoami) $application/Contents/MacOS/MassKillGuard "$@"
}

# What the system keeps about login items, for the app. A record can stay although it does nothing.
loginItemIsRecorded() {
    sudo sfltool dumpbtm 2> /dev/null | awk -v identifier=$applicationIdentifier '
        /^ *#[0-9]+:/ { disposition = "" }
        /^ *Disposition:/ { disposition = $0 }
        /^ *Bundle Identifier:/ && $NF == identifier && disposition ~ /\[enabled/ { isFound = 1 }
        END { exit !isFound }'
}

# The process that shows password dialogs.
dialogProcess() { pgrep -x SecurityAgent; }

closePasswordDialog() {
    local process=$(dialogProcess)
    # It ignores the usual signal.
    [[ -z $process ]] || sudo kill -INT ${(f)process}
    for attempt in {1..50}; do [[ -z $(dialogProcess) ]] && return 0; sleep 0.1; done
    print "the password dialog is still open"
    return 1
}

# Uninstalls without waiting for that, because somebody has to enter a password.
beginUninstalling() {
    rm -f uninstall.status
    ( ./install.sh --uninstall; print $? > uninstall.status ) > uninstall.log 2>&1 < /dev/null &
}

uninstallingEnds() { # <seconds>
    local deadline=$((SECONDS + $1))
    until [[ -s uninstall.status ]]; do
        (( SECONDS < deadline )) || { print "uninstalling has not ended within $1 seconds"; return 1; }
        sleep 0.3
    done
}

# This is not quite what the Cancel button does, but the system gives up its request all the same.
cancelledUninstallingFails() {
    beginUninstalling
    for attempt in {1..300}; do [[ -n $(dialogProcess) || -s uninstall.status ]] && break; sleep 0.1; done
    if [[ -z $(dialogProcess) ]]; then
        print "no password dialog has come up"
    elif closePasswordDialog && uninstallingEnds 60; then
        [[ $(< uninstall.status) == 1 ]] && grep -q 'nothing was removed' uninstall.log && return 0
        print "uninstalling has ended with $(< uninstall.status)"
    fi
    cat uninstall.log
    return 1
}

uninstallingWorks() {
    beginUninstalling
    if ! uninstallingEnds $passwordTime; then
        closePasswordDialog
        uninstallingEnds 60
        cat uninstall.log
        return 1
    fi
    print "uninstalling has ended with $(< uninstall.status):"
    cat uninstall.log
    [[ $(< uninstall.status) == 0 ]]
}

# Everything that has to be gone later, so that a check that finds nothing means something.
everythingIsThere() {
    local loginItem=$(askApp --login-item status)
    for item in $application $program $link $service $data $HOME/$preferences; do
        [[ -e $item ]] || { print "there is no $item"; return 1; }
    done
    serviceIsKnown || { print "the earlier service is not registered"; return 1; }
    [[ $loginItem == on ]] || { print "the app does not open at login: $loginItem"; return 1; }
    security authorizationdb read $right > /dev/null 2>&1 || { print "there is no right $right"; return 1; }
    defaults read $applicationIdentifier CheckMarker > /dev/null || return 1
}

extensionIsGone() {
    extensionIsInstalled || return 0
    extensionLines; extensionProcess
    return 1
}

nothingRuns() { ! pgrep -fl "^($application|/Library/SystemExtensions/[^ ]*/$extension|$program)"; }

noFileIsLeft() {
    local left=()
    # The last ones are what an interrupted installation leaves behind.
    for item in $application $program $link $service $data $HOME/$preferences /private/var/db/mass-kill-guard-installation.*(N); do
        [[ ! -e $item && ! -L $item ]] || left+=($item)
    done
    [[ -z $left ]] || { print -l "these are left:" $left; return 1; }
}

rightIsGone() { ! security authorizationdb read $right 2> /dev/null; }
defaultsAreGone() { ! defaults read $applicationIdentifier 2> /dev/null; }
loginItemIsGone() { ! loginItemIsRecorded; }

# Six programs that nobody misses. A copy of the same program at another place is another program.
startTargets() {
    mkdir -p targets
    for number in {1..6}; do
        cp /bin/sleep targets/target-$number
        # Without a parent, as if somebody else had started them.
        ( targets/target-$number 60 > /dev/null 2>&1 < /dev/null & )
    done
    for attempt in {1..50}; do (( $(targetCount) == 6 )) && return 0; sleep 0.1; done
    print "only $(targetCount) of 6 programs have started"
    return 1
}
targetCount() { pgrep -x 'target-[1-6]' | wc -l; }

killsTargets() { # <exit status to expect> <how many programs to expect afterwards>
    startTargets || return 1
    pkill -x 'target-[1-6]'
    local exitStatus=$? count
    sleep 0.5
    count=$(targetCount)
    # One after the other with a signal that the guard does not care about.
    for process in $(pgrep -x 'target-[1-6]'); do kill -USR1 $process; done
    print "pkill has ended with $exitStatus, and $((count)) of 6 programs were left"
    (( exitStatus == $1 && count == $2 ))
}
# Without the program that the other stages have for this, which has to be built.
stopsPkill() { killsTargets 137 6; }
letsPkillRun() { killsTargets 0 0; }

stage-cancel() {
    if [[ ! -d $application ]]; then
        print "The app is not installed there. Run this without --uninstall first."
        exit 1
    fi
    if ! extensionIsInstalled; then
        print "SKIP  nothing is removed without the password: the extension is gone already, so nobody is asked"
        exit 0
    fi
    if [[ -n $(dialogProcess) ]]; then
        print "a password dialog was open and is closed"
        closePasswordDialog || exit 1
    fi
    # What an ordinary installation does not always have. The finish needs to know how it was.
    askApp --login-item status > earlier-login-item
    askApp --login-item on > /dev/null
    defaults write $applicationIdentifier CheckMarker -bool true
    for attempt in {1..50}; do [[ -e $HOME/$preferences ]] && break; sleep 0.1; done
    [[ -e $settings ]] || sudo mass-kill-guard observe > /dev/null
    removeEarlierService
    # It ends again and again as long as the extension is there.
    registerEarlierService
    if loginItemIsRecorded; then
        touch login-item-is-recorded
    else
        print "SKIP  the login item is gone: it cannot be found in what sfltool prints"
    fi

    expect 'a mass kill is stopped' stopsPkill
    expect 'everything is there that has to be gone later' everythingIsThere
    (( result == 0 )) || return
    expect 'uninstalling fails when the password dialog is closed' cancelledUninstallingFails
    expect 'nothing was removed by that' everythingIsThere
    expect 'the extension still runs' eval '[[ -n $(extensionProcess) ]] && mass-kill-guard status'
    expect 'a mass kill is still stopped' stopsPkill
}

stage-uninstall() {
    if extensionIsInstalled; then
        print "NOW   enter the password on the screen of the virtual machine, where macOS asks for it in a moment."
        print "      This waits for $((passwordTime / 60)) minutes."
    fi
    expect 'uninstalling works' uninstallingWorks
    if [[ -s uninstall.status && $(< uninstall.status) == 3 ]]; then
        print "Restart the virtual machine, and then run this again."
    fi
    (( result == 0 )) || return
    expect 'no extension is active any more' extensionIsGone
    expect 'nothing of it runs' nothingRuns
    expect 'no file is left' noFileIsLeft
    expect 'the earlier service is gone' serviceIsGone
    expect 'the right is gone' rightIsGone
    expect 'the defaults of the app are gone' defaultsAreGone
    [[ -e login-item-is-recorded ]] && expect 'the login item is gone' loginItemIsGone
    expect 'a mass kill goes ahead' letsPkillRun
}

# Puts back what the check has added, unless it is uninstalled.
finishUninstalling() {
    # Whoever waits for the password gives up then.
    closePasswordDialog
    [[ ! -e uninstall.log ]] || uninstallingEnds 30
    [[ -d $application ]] || return
    removeEarlierService
    [[ $(< earlier-login-item) == off ]] && askApp --login-item off
    defaults delete $applicationIdentifier CheckMarker
}

stage-finish() {
    [[ -e earlier-login-item ]] && finishUninstalling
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
usage="usage: check-installation.zsh <user@host> [--restart | --uninstall] [--scratch-path <path>] [--derived-data-path <path>]"
host=${1:?$usage}; shift
restarts=false uninstalls=false scratchPath=$packageDirectory/.build derivedDataPath=$repositoryDirectory/.build/DerivedData
while (( $# )); do
    case $1 in
        --restart) restarts=true; shift ;;
        --uninstall) uninstalls=true; shift ;;
        --scratch-path) scratchPath=${2:?$usage}; shift 2 ;;
        --derived-data-path) derivedDataPath=${2:?$usage}; shift 2 ;;
        *) print -u2 "unknown option: $1"; exit 64 ;;
    esac
done
if $restarts && $uninstalls; then print -u2 "choose one: --restart and --uninstall exclude each other"; exit 64; fi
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

sendPayload() {
    ssh $connection $host "sudo rm -rf $remoteDirectory && mkdir $remoteDirectory" || exit 1
    wasSent=true
    tar -C $payload -cf - . | ssh $connection $host "tar -xf - -C $remoteDirectory" || exit 1
}

payload=$staging/payload
mkdir $payload
cp $repositoryDirectory/install.sh ${0:A} $payload/

if $uninstalls; then
    sendPayload
    inside cancel
    # Nobody should enter a password for something that has failed already.
    (( result == 0 )) && inside uninstall
    exit $result
fi

# No virtual machine is registered with the team, and a signature would not survive the change below.
$repositoryDirectory/install.sh --build-only $payload/first --ad-hoc --scratch-path $scratchPath --derived-data-path $derivedDataPath \
    > $staging/build.log 2>&1 || { tail -30 $staging/build.log; exit 1; }
queue=()
(( $+commands[queued-build] )) && queue=(queued-build nice)
$queue swift build --package-path $packageDirectory --scratch-path $scratchPath --configuration release --product mass-kill-guard-checks \
    > $staging/build.log 2>&1 || { tail -30 $staging/build.log; exit 1; }
cp $(swift build --package-path $packageDirectory --scratch-path $scratchPath --configuration release --show-bin-path)/mass-kill-guard-checks $payload/

# An update is the same app with a version that is one minute newer. It is signed where it is installed.
firstVersion=$(plutil -extract CFBundleVersion raw $payload/first/MassKillGuard.app/Contents/Info.plist) || exit 1
secondVersion=${firstVersion%.*}.$((${firstVersion##*.} + 1))
cp -R $payload/first $payload/second
for information in $payload/second/MassKillGuard.app/Contents{,/Library/SystemExtensions/$extension.systemextension/Contents}/Info.plist; do
    plutil -replace CFBundleVersion -string $secondVersion $information || exit 1
done

sendPayload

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
    # Without it nobody could tell whether the machine has restarted.
    session=$(ssh $connection $host 'sysctl -n kern.bootsessionuuid') && [[ -n $session ]] \
        || { print "FAIL  the virtual machine does not say when it was started"; exit 1; }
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

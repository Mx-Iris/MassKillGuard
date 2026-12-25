#!/bin/zsh -f
# Checks the app in a macOS virtual machine: that it connects, that it shows what the guard does and
# has done, that nothing is allowed without the password, that the settings window follows the
# settings, that it comes back after a crash of the extension, that the user is notified once and by
# whom, that a long log does not slow it down, and that nothing depends on it.
#
#   check-app.zsh <user@host> [options]
#
#   --output <directory>         Where the pictures of the interface go. Without it none are taken.
#   --update                     First build the app and install it there.
#   --scratch-path <path>        Where SwiftPM builds, with --update.
#   --derived-data-path <path>   Where Xcode builds, with --update.
#
# The app and its extension have to be installed and allowed there already, which
# check-installation.zsh does once. After a change --update is enough: it installs the new version
# over the old one, and nobody has to allow it again.
#
# Nothing is ever run on this Mac; it only builds. The virtual machine needs its user logged in at
# the screen, key-based ssh, and sudo without a password.
#
# The app says in the system log what it shows, and that is what this reads. How it looks is for
# somebody to see: the pictures have no glass, and nobody clicks on anything.
#
# Nobody can enter the password here either. The check opens the password dialog and then ends the
# process that shows it, so somebody at the screen sees it come and go.
#
# Whether the app may notify is up to its user, who has to allow it once: with Allow… in the window of
# the app, and then in the question of the system. Without that this says SKIP where the app should
# have done it, and only checks that the extension does.
#
# At the end the settings and a pause are as they were, no password dialog is open, and the app is.
#
# Exit status: 0 when all went well.

set -u
application=/Applications/MassKillGuard.app
extension=com.JH.MassKillGuard.Extension
settings="/Library/Application Support/MassKillGuard/Configuration.json"
pause=/var/db/mass-kill-guard/pause
pass=/var/db/mass-kill-guard/pass
log=/Library/Logs/MassKillGuard/events.jsonl
remoteDirectory=mass-kill-guard-app-check

# MARK: - What runs in the virtual machine

# This file is sent there and called with --inside.

result=0
expect() { # <description> <command> [<argument> ...]
    local description=$1; shift
    # Not in a subshell, because the commands remember how far they have read.
    if "$@" > output 2>&1; then
        print "PASS  $description"
    else
        print "FAIL  $description"
        tail -12 output | sed 's/^/      /'
        result=1
    fi
}

skip() { print "SKIP  $1"; }

# What the app and the extension have said since the check began, each line with the second of the day
# before it.
appLines() {
    sudo /usr/bin/log show --start $startTime --style compact \
        --predicate 'subsystem == "local.mass-kill-guard" AND ((process == "MassKillGuard" AND eventMessage BEGINSWITH "app: ") OR eventMessage BEGINSWITH "guard: ")' 2> /dev/null \
        | sed -nE 's/^[0-9-]+ ([0-9]+):([0-9]+):([0-9.]+) [^]]*\] [^]]*\] ((app|guard): .*)$/\1 \2 \3 \4/p' \
        | awk '{ time = $1 * 3600 + $2 * 60 + $3; $1 = $2 = $3 = ""; sub(/^ +/, ""); printf "%.3f %s\n", time, $0 }'
}

# The number of the last line that somebody has waited for.
seen=0
# Waits for a line after that one, and remembers when it was written.
waitFor() { # <pattern> [<seconds>]
    local lines=() index deadline=$((SECONDS + ${2:-15}))
    while true; do
        lines=(${(f)"$(appLines)"})
        for ((index = seen + 1; index <= $#lines; index++)); do
            if [[ ${lines[index]#* } == ${~1} ]]; then
                seen=$index matchTime=${lines[index]%% *} matchText=${lines[index]#* }
                return 0
            fi
        done
        (( SECONDS < deadline )) || break
        sleep 0.3
    done
    print "nothing like '$1' among:"
    print -l -- ${lines[seen + 1,-1]}
    return 1
}

# Changes something with the command line and waits until the app shows it.
shows() { # <state> <argument of the command line> ...
    sudo mass-kill-guard "${@:2}" || return 1
    waitFor "app: state=$1 build=$version"
}

extensionProcess() { pgrep -f "^/Library/SystemExtensions/[^ ]*/$extension\$"; }
appProcess() { pgrep -f "^$application/Contents/MacOS/MassKillGuard( |\$)"; }

# Opens the window when the app runs already.
openApp() { # [<argument of the app> ...]
    # The app belongs to the user at the screen, not to this connection.
    sudo launchctl asuser $(id -u) sudo -n -u $(whoami) /usr/bin/open $application ${1:+--args} "$@"
}

quitApp() {
    local process=$(appProcess)
    [[ -z $process ]] || kill ${(f)process}
    for attempt in {1..50}; do [[ -z $(appProcess) ]] && return 0; sleep 0.1; done
    print "the app still runs"
    return 1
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

appAsksForPassword() { # <argument of the app> ...
    quitApp && openApp "$@" || return 1
    waitFor 'app: request=allow waiting' 30 || return 1
    for attempt in {1..100}; do [[ -n $(dialogProcess) ]] && return 0; sleep 0.1; done
    print "no password dialog has come up within ten seconds"
    return 1
}

# This is not quite what the Cancel button does. The system reports that as cancelled, and the app
# says nothing then. When the process of the dialog is gone it reports an internal error, which is
# -60008, and the app has to say that the password could not be checked.
nothingIsAllowedWithoutPassword() {
    closePasswordDialog || return 1
    waitFor 'app: request=allow outcome=*' 20 || return 1
    print -r -- "the app has got: ${matchText#app: request=allow }" | tee refusal
    if sudo test -e $pass; then print "the next mass kill is allowed"; return 1; fi
    [[ $matchText == *outcome=cancelled* || $matchText == *outcome=not-authorized*-60008* ]]
}

permissionShows() {
    sudo mass-kill-guard allow && waitFor 'app: next-kill=allowed'
}

# Long before the minute is over.
usedPermissionIsGone() {
    pkill -x 'target-[1-6]'
    local exitStatus=$?
    waitFor 'app: next-kill=stopped' 10 || return 1
    print "pkill ended with $exitStatus, and $(targetCount) of 6 programs are left"
    (( exitStatus == 0 && $(targetCount) == 0 ))
}

settingsWindowFollows() {
    quitApp && openApp --show-settings || return 1
    waitFor 'app: settings-window=shown' 30 || return 1
    waitFor 'app: settings signals=enforce programs=* edited=false' || return 1
    sudo mass-kill-guard observe && waitFor 'app: settings signals=observe programs=* edited=false' || return 1
    sudo mass-kill-guard enforce && waitFor 'app: settings signals=enforce programs=* edited=false'
}

# With the owner and the rights that the guard gives the file.
replaceSettings() { # <file>
    sudo install -m 644 -o root -g wheel $1 new-settings && sudo mv new-settings $settings
}

# The command line cannot protect an app, so this writes the file. No other settings can pass for
# these, because nobody else sets this limit.
settingsWindowShowsProtectedApp() {
    local result=1
    sudo cat $settings > settings-before || return 1
    print -r -- '{ "signalMode": "enforce", "policy": { "programLimit": 47,
        "protectedApps": [{ "path": "/System/Applications/Calculator.app" }] } }' > settings-with-app
    replaceSettings settings-with-app && waitFor 'app: settings signals=enforce programs=47 * apps=1 edited=false' && result=0
    # Whatever has come of it, the checks that follow need the limits as they were.
    replaceSettings settings-before && waitFor 'app: settings signals=enforce programs=* edited=false' && return $result
}

# After a crash the app either never said that the extension is away, because it was back that soon,
# or said so within five seconds.
crashShowsInTime() {
    local lost back away=
    sudo kill -KILL $(extensionProcess) || return 1
    waitFor 'app: connection=lost' || return 1
    lost=$matchTime
    local first=$seen
    waitFor 'app: connection=established' 60 || return 1
    back=$matchTime
    # The app goes on saying that nothing runs for three seconds, so that it can be read.
    sleep 4
    local lines=(${(f)"$(appLines)"})
    lines=(${lines[first + 1,-1]})
    local absences=(${(M)lines:#* app: state=not-running *}) states=(${(M)lines:#* app: state=*})
    # Without a default there is an error when it never said so, because of `set -u`.
    away=${${absences[1]:-}%% *}
    print "the extension was away for $((back - lost)) seconds" | tee absence
    if [[ -n $away ]]; then
        print "the app said so after $((away - lost)) seconds" | tee -a absence
        (( away - lost <= 5 )) || return 1
        [[ ${states[-1]} == *"state=protecting build=$version" ]] \
            || { print "it does not protect again:"; print -l -- $lines; return 1; }
    else
        (( back - lost <= 5 )) || { print "the app has not said so"; return 1; }
    fi
}

# Six programs that nobody misses. A copy of the same program at another place is another program.
startTargets() {
    mkdir -p targets
    for number in {1..6}; do
        cp /bin/sleep targets/target-$number
        # Without a parent, as if somebody else had started them.
        ( targets/target-$number 600 > /dev/null 2>&1 < /dev/null & )
    done
    for attempt in {1..50}; do (( $(targetCount) == 6 )) && return 0; sleep 0.1; done
    print "only $(targetCount) of 6 programs have started"
    return 1
}
targetCount() { pgrep -x 'target-[1-6]' | wc -l; }
# One after the other with a signal that the guard does not care about.
endTargets() { for process in $(pgrep -x 'target-[1-6]'); do kill -USR1 $process; done; }

# From a shell of its own each time: the user hears of the same source only once within ten seconds.
massKillIsStopped() { # [<argument of pkill> ...]
    (( $# )) || set -- -x 'target-[1-6]'
    killTime=$(date '+%Y-%m-%d %H:%M:%S')
    # With something after it, the shell does not become pkill itself.
    zsh -fc 'pkill "$@"; exit $?' zsh "$@"
    local exitStatus=$?
    sleep 0.3
    print "pkill ended with $exitStatus, and $(targetCount) of 6 programs are left"
    (( exitStatus == 137 && $(targetCount) == 6 ))
}

eventReachesApp() {
    massKillIsStopped && waitFor 'app: event outcome=stopped command=*target-*'
}

# `unknown` when the app does not say so in time.
notificationPermission() {
    local permission
    for attempt in {1..20}; do
        permission=$(appLines | sed -n 's/^[0-9.]* app: notifications permission=//p' | tail -1)
        [[ -n $permission ]] && break
        sleep 0.5
    done
    print -- ${permission:-unknown}
}

# Whether the system has got a notification from somebody since the last mass kill.
isPresented() { # <bundle identifier>
    sudo /usr/bin/log show --start $killTime --style compact \
        --predicate 'process == "usernoted" AND eventMessage BEGINSWITH "Presenting"' 2> /dev/null \
        | grep -qF "Presenting <NotificationRecord app:\"$1\""
}
isPresentedSoon() { # <bundle identifier>
    for attempt in {1..15}; do isPresented $1 && return 0; sleep 0.3; done
    print "the system has got no notification from $1"
    return 1
}

# Both of these are about the last mass kill. The extension says who did it once for each event.
appNotifies() { # <pattern for the command>
    waitFor "app: notification outcome=* command=$1" 10 || return 1
    [[ $matchText == 'app: notification outcome=posted '* ]] || { print -r -- $matchText; return 1; }
    waitFor "guard: notification by=* command=$1" 10 || return 1
    [[ $matchText == 'guard: notification by=app '* ]] || { print -r -- $matchText; return 1; }
    isPresentedSoon com.JH.MassKillGuard || return 1
    if isPresented com.apple.ScriptEditor2; then print "the extension has notified the user too"; return 1; fi
}
extensionNotifies() { # <pattern for the command>
    waitFor "guard: notification by=* command=$1" 10 || return 1
    [[ $matchText == 'guard: notification by=osascript '* ]] || { print -r -- $matchText; return 1; }
    isPresentedSoon com.apple.ScriptEditor2
}
extensionNotifiesInsteadOfApp() { # <pattern for the command>
    waitFor "app: notification outcome=* command=$1" 10 || return 1
    [[ $matchText == 'app: notification outcome=not-allowed '* ]] || { print -r -- $matchText; return 1; }
    extensionNotifies $1
}

# Not the latest event, which could be selected by accident.
showOpensEvent() {
    local first=$seen event
    event=$(grep -F '"commandLine":["pkill","-x","target-[1-6]"]' $log | grep -F '"outcome":"stopped"' | tail -1)
    [[ -n $event ]] || { print "the event is not in the log"; return 1; }
    quitApp && openApp --respond-to-notification show $event || return 1
    waitFor 'app: window=shown *' 30 || return 1
    # The window can come before or after the event is found.
    seen=$first
    waitFor 'app: list selected=stopped command=pkill -x target-*' 20
}

allowAsksForPassword() {
    appAsksForPassword --respond-to-notification allow-next-kill "$(tail -1 $log)"
}

windowShowsNewEvent() {
    openApp && waitFor 'app: window=shown *' 20 || return 1
    # Unlike any command before, so that no earlier event can pass for this one.
    massKillIsStopped -f 'targets/(target|window)-[1-6]' \
        && waitFor 'app: list events=* latest=stopped command=*window*'
}

# Two files that are as long as the guard lets them get.
largeLogOpensInTime() {
    local number=10500 first=$seen milliseconds file
    mkdir large
    for file in large/events.jsonl{.1,}; do
        awk -v number=$number 'BEGIN {
            for (program = 1; program <= 20; program++)
                programs = programs (program > 1 ? "," : "") "\"/Applications/Application Number " program ".app\":" program
            for (line = 1; line <= number; line++)
                printf "{\"ancestors\":[\"/bin/zsh\",\"/sbin/launchd\"],\"commandLine\":[\"pkill\",\"-f\",\"large-%d\"]," \
                    "\"date\":\"2026-12-01T%02d:%02d:%02dZ\",\"layer\":\"launch\",\"outcome\":\"%s\"," \
                    "\"programs\":{%s},\"reason\":\"manyPrograms(20)\",\"user\":501}\n", \
                    line, line / 3600, line / 60 % 60, line % 60, line % 2 ? "stopped" : "observed", programs
        }' > $file
        (( $(stat -f %z $file) > 10000000 )) || { print "$file is too short"; return 1; }
    done
    quitApp && openApp --show-log $PWD/large/events.jsonl || return 1
    waitFor 'app: window=shown milliseconds=*' 20 || return 1
    milliseconds=${matchText##*=}
    print "the window was there after $milliseconds milliseconds" | tee opening
    # Reading can be done before the window is there.
    seen=$first
    waitFor "app: list events=$((2 * number)) complete=true latest=observed command=pkill -f large-$number" 20 || return 1
    (( milliseconds <= 1500 ))
}

draw() { # <argument of the app>
    sudo launchctl asuser $(id -u) sudo -n -u $(whoami) $application/Contents/MacOS/MassKillGuard $1 $PWD/pictures
}

menuHas() { # <state> <regular expression for a line>
    grep -qE "^ *$2\$" pictures/menu-$1.txt && return 0
    print "nothing like '$2' in the menu $1:"
    cat pictures/menu-$1.txt
    return 1
}

interfaceIsDrawn() {
    mkdir pictures
    draw --render-interface && draw --render-log || return 1
    for state in protecting observing paused allowed waiting not-running not-running-events launch-event signal-event long-command no-matches missing-event; do
        for needed in window-$state-{light,dark}.png menu-$state.txt; do
            [[ -s pictures/$needed ]] || { print "there is no $needed"; return 1; }
        done
    done
    for state in unchanged changed invalid changed-elsewhere broken-file not-running waiting protected-apps{,-missing,-many}; do
        for needed in settings-$state-{light,dark}.png; do
            [[ -s pictures/$needed ]] || { print "there is no $needed"; return 1; }
        done
    done
    for event in launch signal long-command one-program without-pane long-directory without-place protected-{launch,signal}; do
        grep -qFx '[Show] [Allow Next Time…]' pictures/notification-$event.txt || { print "there is no notification-$event.txt with both buttons"; return 1; }
    done
    for event in protected-{launch,signal}; do
        grep -qFx 'Protected program not ended' pictures/notification-$event.txt || { print "notification-$event.txt does not say that the program was not ended"; return 1; }
    done
    if grep -l sudo pictures/notification-*.txt; then print "a notification with a button tells how to do without"; return 1; fi
    [[ -s pictures/log-light.png ]] || { print "there is no picture of the real log"; return 1; }
    menuHas protecting 'Allow Next Mass Kill…' && menuHas protecting '15 Minutes…' && menuHas paused Resume \
        && menuHas allowed 'Next mass kill: allowed until .*' && menuHas waiting 'Waiting for the password….*' \
        && menuHas waiting 'Allow Next Mass Kill… *\(disabled\)' || return 1
    if menuHas not-running 'Allow Next.*' > /dev/null; then print "something can be allowed without a guard"; return 1; fi
    # An item that can be chosen and does nothing.
    ! grep -F '(does nothing)' pictures/menu-*.txt
}

restore() {
    # Nothing may keep this from being done, not even that nobody reads any more.
    trap '' PIPE
    endTargets
    quitApp
    closePasswordDialog
    # Whatever a check has allowed must not be left for anybody else.
    sudo rm -f $pass
    for file in $settings $pause; do
        if [[ -e saved-${file:t} ]]; then
            sudo cp -p saved-${file:t} new-${file:t} && sudo mv new-${file:t} $file
        else
            sudo rm -f $file
        fi
    done
    openApp
    cd && sudo rm -rf $remoteDirectory
}

if [[ ${1:-} == --inside ]]; then
    takesPictures=$2
    # The standard output is for the pictures, so everything that somebody should read goes to the
    # standard error.
    exec 3>&1 >&2
    path=(/usr/local/bin $path)
    cd ${0:A:h} || exit 1
    if ! mass-kill-guard status > /dev/null || [[ -z $(extensionProcess) || ! -d $application ]]; then
        print "The app is not installed there, or nobody has allowed its extension. Run check-installation.zsh first."
        exit 1
    fi
    version=$(plutil -extract CFBundleVersion raw $application/Contents/Info.plist)
    startTime=$(date '+%Y-%m-%d %H:%M:%S')
    for file in $settings $pause; do [[ -e $file ]] && sudo cp -p $file saved-${file:t}; done
    trap restore EXIT
    # Without a terminal, all that this notices of a connection that ends is that nobody reads what
    # it prints.
    trap 'exit 1' INT TERM HUP PIPE

    print "checking version $version"
    quitApp
    if [[ -n $(dialogProcess) ]]; then
        print "a password dialog was open and is closed"
        closePasswordDialog || exit 1
    fi
    # One that has run out leaves its file.
    sudo rm -f $pass
    sudo mass-kill-guard resume > /dev/null
    sudo mass-kill-guard observe > /dev/null
    openApp
    expect 'the app connects to the extension' waitFor 'app: connection=established' 30
    expect 'it knows that signals are only recorded' waitFor "app: state=observing build=$version"
    expect 'it shows when signals are stopped too' shows protecting enforce
    expect 'it shows a pause' shows paused pause --for 60
    expect 'it shows the end of a pause' shows protecting resume
    expect 'it shows a short pause' shows paused pause --for 3
    expect 'it shows that this one is over by itself' waitFor "app: state=protecting build=$version"
    expect 'it asks for the password to allow the next mass kill' appAsksForPassword --allow-next-kill
    expect 'without the password nothing is allowed, and nobody waits any longer' nothingIsAllowedWithoutPassword
    [[ -e refusal ]] && sed 's/^/      /' refusal
    expect 'an open settings window follows the command line' settingsWindowFollows
    expect 'it shows an app that somebody has protected in the file' settingsWindowShowsProtectedApp
    expect 'it connects again after a crash of the extension, and says in time that it was away' crashShowsInTime
    [[ -e absence ]] && sed 's/^/      /' absence
    expect 'six programs run' startTargets
    expect 'a mass kill is stopped, and the app hears of it' eventReachesApp
    permission=$(notificationPermission)
    if [[ $permission == allowed ]]; then
        expect 'the app notifies the user, and the extension does not do it again' appNotifies '*target-*'
    else
        skip "the app may not notify anybody (permission: $permission), so nobody has checked that it does"
        expect 'the app says that it does not notify anybody, and the extension does it' extensionNotifiesInsteadOfApp '*target-*'
    fi
    expect 'a permission from the command line shows' permissionShows
    expect 'the next mass kill goes ahead, and at once nothing is allowed any more' usedPermissionIsGone
    expect 'the six programs run again' startTargets
    expect 'the window shows it in the list without being told to' windowShowsNewEvent
    expect '"Show" in a notification starts the app and opens the window with that event' showOpensEvent
    expect '"Allow Next Time…" in a notification starts the app and asks for the password' allowAsksForPassword
    expect 'that alone allows nothing, and neither does closing the password dialog' nothingIsAllowedWithoutPassword
    expect 'with twenty megabytes of events the window opens within a second or so' largeLogOpensInTime
    [[ -e opening ]] && sed 's/^/      /' opening
    expect 'the app can be ended' quitApp
    expect 'without the app a mass kill is stopped all the same' massKillIsStopped -f 'targets/(target|quit)-[1-6]'
    expect 'and then the extension notifies the user' extensionNotifies '*quit*'
    if $takesPictures; then
        expect 'the app draws its interface without opening anything' interfaceIsDrawn
        [[ -d pictures ]] && tar -C pictures -cf - . >&3
    fi
    exit $result
fi

# MARK: - What runs on this Mac

repositoryDirectory=${0:A:h:h}
usage="usage: check-app.zsh <user@host> [--output <directory>] [--update] [--scratch-path <path>] [--derived-data-path <path>]"
host=${1:?$usage}; shift
output= updates=false buildOptions=()
while (( $# )); do
    case $1 in
        --output) output=${2:?$usage}; shift 2 ;;
        --update) updates=true; shift ;;
        --scratch-path | --derived-data-path) buildOptions+=($1 ${2:?$usage}); shift 2 ;;
        *) print -u2 "unknown option: $1"; exit 64 ;;
    esac
done
connection=(-o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=15)

# Before the build, so that nobody waits for nothing.
facts=$(ssh $connection $host 'sysctl -n kern.hv_vmm_present; [[ $(stat -f %Su /dev/console) == $(whoami) ]] && print 1 || print 0; sudo -n true && print 1') \
    || { print -u2 "cannot use $host"; exit 1; }
[[ $facts == $'1\n1\n1' ]] || {
    print -u2 "$host has to be a virtual machine with its user logged in at the screen and sudo without a password"
    exit 1
}

staging=$(mktemp -d ${TMPDIR:-/tmp}/mass-kill-guard.XXXXXX)
trap 'rm -r $staging' EXIT
trap 'exit 1' INT TERM HUP
mkdir $staging/payload $staging/pictures
cp ${0:A} $staging/payload/

prepare="sudo rm -rf $remoteDirectory && mkdir $remoteDirectory && tar -xf - -C $remoteDirectory"
if $updates; then
    # No virtual machine is registered with the team.
    $repositoryDirectory/install.sh --build-only $staging/payload/products --ad-hoc $buildOptions > $staging/build.log 2>&1 \
        || { tail -30 $staging/build.log; exit 1; }
    cp $repositoryDirectory/install.sh $staging/payload/
    tar -C $staging/payload -cf - . \
        | ssh $connection $host "$prepare && cd $remoteDirectory && ./install.sh --products products && rm -rf products" || exit 1
    prepare="tar -xf - -C $remoteDirectory"
    rm -rf $staging/payload/{products,install.sh}
fi

# One connection for everything: this file goes in, and the pictures come out.
tar -C $staging/payload -cf - . \
    | ssh $connection $host "$prepare && $remoteDirectory/check-app.zsh --inside ${${output:+true}:-false}" > $staging/pictures.tar
result=$pipestatus[2]
if [[ -n $output && -s $staging/pictures.tar ]]; then
    mkdir -p $output && tar -C $output -xf $staging/pictures.tar && print "the pictures are in ${output:A}" || result=1
fi
exit $result

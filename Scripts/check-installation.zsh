#!/bin/zsh -f
# Installs the guard in a macOS virtual machine, uses it, restarts the machine if asked, and removes it.
#
#   check-installation.zsh <user@host> [--restart] [--scratch-path <path>]
#
# Needs the same virtual machine as run-virtual-machine-checks.zsh. Exit status: 0 when all went well.

set -u
repositoryDirectory=${0:A:h:h}
packageDirectory=$repositoryDirectory/MassKillGuardPackage
host=${1:?usage: check-installation.zsh <user@host> [--restart] [--scratch-path <path>]}; shift
restarts=false scratchPath=$packageDirectory/.build
while (( $# )); do
    case $1 in
        --restart) restarts=true; shift ;;
        --scratch-path) scratchPath=$2; shift 2 ;;
        *) print -u2 "unknown option: $1"; exit 64 ;;
    esac
done
connection=(-o BatchMode=yes -o ConnectTimeout=5)
queue=()
(( $+commands[queued-build] )) && queue=(queued-build nice)
$queue swift build --package-path $packageDirectory --scratch-path $scratchPath --configuration release --product mass-kill-guard > /dev/null || exit 1
program=$(swift build --package-path $packageDirectory --scratch-path $scratchPath --configuration release --show-bin-path)/mass-kill-guard

result=0
expect() { # <description> <command in the virtual machine>
    if ssh $connection $host "PATH=/usr/local/bin:\$PATH; $2" > /dev/null 2>&1; then print "PASS  $1"; else print "FAIL  $1"; result=1; fi
}
[[ $(ssh $connection $host 'sysctl -n kern.hv_vmm_present') == 1 ]] || { print -u2 "$host is not a virtual machine"; exit 1; }
ssh $connection $host 'rm -rf mass-kill-guard-installation && mkdir mass-kill-guard-installation' || exit 1
scp -q $connection $program $repositoryDirectory/{install.sh,local.mass-kill-guard.plist} ${host}:mass-kill-guard-installation/
install='cd mass-kill-guard-installation && ./install.sh --program ./mass-kill-guard'
expect 'installing' $install
expect 'installing again' $install
expect 'an ordinary user can see the status' 'mass-kill-guard status | grep -q "signals: observing"'
expect 'an ordinary user cannot replace the program' '! touch /Library/PrivilegedHelperTools/local.mass-kill-guard && ! touch /Library/PrivilegedHelperTools/x'
expect 'a service that ends comes back' 'old=$(sudo launchctl print system/local.mass-kill-guard | awk "/pid = /{print \$3}"); sudo kill -KILL $old; sleep 12; new=$(sudo launchctl print system/local.mass-kill-guard | awk "/pid = /{print \$3}"); [[ -n $new && $new != $old ]] && mass-kill-guard status'
expect 'enforcing survives' 'sudo mass-kill-guard enforce && mass-kill-guard status | grep -q "signals: enforcing"'
if $restarts; then
    # The machine logs in again by itself, so a new Finder tells that somebody was logged out.
    expect 'logging out works while signals are stopped' 'old=$(pgrep -x Finder); sudo launchctl asuser $(id -u) sudo -n -u $(whoami) launchctl reboot logout; for i in {1..40}; do new=$(pgrep -x Finder); [[ -n $new && $new != $old ]] && exit 0; sleep 1; done; exit 1'
    ssh $connection $host 'sudo shutdown -r now' > /dev/null 2>&1
    sleep 15
    for attempt in {1..60}; do ssh $connection $host '/usr/local/bin/mass-kill-guard status' > /dev/null 2>&1 && break; sleep 2; done
    expect 'it runs after a restart, with its settings' 'mass-kill-guard status | grep -q "signals: enforcing"'
    expect 'nothing was stopped by logging out and restarting' '! grep -q "\"outcome\":\"stopped\"" /Library/Logs/MassKillGuard/events.jsonl'
fi
expect 'uninstalling' 'cd mass-kill-guard-installation && ./install.sh --uninstall'
expect 'nothing is left' '! sudo launchctl print system/local.mass-kill-guard && ! ls /Library/PrivilegedHelperTools/local.mass-kill-guard /Library/LaunchDaemons/local.mass-kill-guard.plist /usr/local/bin/mass-kill-guard /var/db/mass-kill-guard "/Library/Application Support/MassKillGuard" /Library/Logs/MassKillGuard 2>/dev/null | grep -q .'
ssh $connection $host 'rm -rf mass-kill-guard-installation'
exit $result

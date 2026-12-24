#!/bin/zsh -f
# Builds the package here and runs its unit tests and its checks in a macOS virtual machine.
#
#   run-virtual-machine-checks.zsh <user@host> [options]
#
#   --virtual-machine <name>   Start this VirtualBuddy machine first and save it afterwards,
#                              unless it is running already.
#   --only <text>              Run only the checks whose name contains the text, and no unit tests.
#   --tests-only               Run only the unit tests.
#   --allow-dangerous          Also run the checks that end everything on the machine if the guard fails.
#   --scratch-path <path>      Where SwiftPM builds.
#
# Nothing is ever run on this Mac; it only builds. The checks end processes for real, so use a
# virtual machine nobody is working in.
#
# The virtual machine needs System Integrity Protection turned off, because the programs are signed
# ad hoc although they carry a restricted entitlement; key-based ssh; and sudo without a password.
# It needs no Xcode: what the unit tests link is sent along.
#
# Exit status: 0 when everything passed.

set -u
packageDirectory=${0:A:h:h}/MassKillGuardPackage
host=${1:?usage: run-virtual-machine-checks.zsh <user@host> [options]}; shift
machine= only= runsTests=true runsChecks=true danger=
scratchPath=$packageDirectory/.build
while (( $# )); do
    case $1 in
        --virtual-machine) machine=$2; shift 2 ;;
        --only) only=$2; runsTests=false; shift 2 ;;
        --tests-only) runsChecks=false; shift ;;
        --allow-dangerous) danger="ALLOWS_DANGEROUS_CHECKS=1"; shift ;;
        --scratch-path) scratchPath=$2; shift 2 ;;
        *) print -u2 "unknown option: $1"; exit 64 ;;
    esac
done
[[ -d $packageDirectory/Sources/mass-kill-guard-checks ]] || runsChecks=false

staging=$(mktemp -d ${TMPDIR:-/tmp}/mass-kill-guard.XXXXXX)
connection=(-o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=15)
startedMachine=false
cleanUp() {
    ssh $connection $host 'sudo -n rm -rf mass-kill-guard-run' 2> /dev/null
    if $startedMachine; then vbctl save $machine > /dev/null; fi
    rm -r $staging
}
trap cleanUp EXIT

# `queued-build` serializes builds on the machines that have it.
queue=()
(( $+commands[queued-build] )) && queue=(queued-build nice)
$queue swift build --package-path $packageDirectory --scratch-path $scratchPath --build-tests \
    > $staging/build.log 2>&1 || { tail -30 $staging/build.log; exit 1; }
products=$(swift build --package-path $packageDirectory --scratch-path $scratchPath --show-bin-path)

payload=$staging/payload
mkdir -p $payload/Frameworks
if $runsTests; then
    developer=$(xcode-select -p) platform=$(xcode-select -p)/Platforms/MacOSX.platform/Developer
    cp -R $products/*Tests.xctest $developer/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper $payload/
    cp -R $platform/Library/Frameworks/*.framework $platform/Library/PrivateFrameworks/XC*.framework \
        $platform/usr/lib/{libXCTestSwiftSupport,lib_TestingInterop}.dylib $payload/Frameworks/
fi
if $runsChecks; then
    cp $products/{mass-kill-guard,mass-kill-guard-checks} $payload/
    plutil -create xml1 $staging/entitlements.plist
    plutil -insert 'com\.apple\.developer\.endpoint-security\.client' -bool true $staging/entitlements.plist
    codesign --force --sign - --entitlements $staging/entitlements.plist $payload/mass-kill-guard 2> /dev/null || exit 1
fi

if [[ -n $machine ]] && ! vbctl list --running | grep -qF $machine; then
    vbctl start $machine > /dev/null && startedMachine=true
fi
for attempt in {1..20}; do ssh $connection $host true 2> /dev/null && break; sleep 1; done
ssh $connection $host 'sudo -n rm -rf mass-kill-guard-run && mkdir mass-kill-guard-run' || exit 1
tar -C $payload -cf - . | ssh $connection $host 'tar -xf - -C mass-kill-guard-run' || exit 1

result=0
if $runsTests; then
    ssh $connection $host '
        cd mass-kill-guard-run; result=0
        export DYLD_FRAMEWORK_PATH=$PWD/Frameworks DYLD_LIBRARY_PATH=$PWD/Frameworks
        for bundle in *Tests.xctest; do
            program=$PWD/$bundle/Contents/MacOS/${bundle%.xctest}
            ./swiftpm-testing-helper --test-bundle-path $program $program --testing-library swift-testing > tests.log 2>&1 || result=1
            grep -E "recorded an issue|Test run with|rror:" tests.log
        done
        exit $result' || result=1
fi
if $runsChecks; then
    # The checks keep going when the connection ends, so their output goes through a file.
    ssh $connection $host "
        cd mass-kill-guard-run
        sudo -n $danger ./mass-kill-guard-checks ./mass-kill-guard ${(qq)only} < /dev/null > checks.log 2>&1; code=\$?
        cat checks.log; exit \$code" || result=1
fi
exit $result

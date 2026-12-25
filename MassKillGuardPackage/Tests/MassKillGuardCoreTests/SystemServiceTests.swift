@testable import MassKillGuardCore
import System
import Testing

@Suite("Services of the system")
struct SystemServiceTests {
    @Test("those that end processes as a part of their work are left alone", arguments: [
        "/sbin/launchd", "/sbin/shutdown", "/usr/libexec/runningboardd", "/usr/sbin/cfprefsd",
        "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow",
        "/System/Library/PrivateFrameworks/CoreSymbolication.framework/Versions/A/coresymbolicationd",
    ] as [FilePath])
    func services(path: FilePath) {
        #expect(SystemService.contains(path))
    }

    @Test("programs that people control are none, wherever they are", arguments: [
        "/bin/zsh", "/usr/bin/perl", "/usr/bin/pkill", "/opt/homebrew/bin/python3", "/sbinary/x",
        "/System/Library/Frameworks/Tcl.framework/Versions/8.5/tclsh8.5",
        "/System/Library/Frameworks/Ruby.framework/Versions/2.6/usr/bin/ruby",
        "/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc",
        "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
        "/System/Applications/Automator.app/Contents/MacOS/Automator",
    ] as [FilePath])
    func others(path: FilePath) {
        #expect(!SystemService.contains(path))
    }

    @Test("Activity Monitor is told from everything else, also from its neighbours")
    func activityMonitor() {
        #expect(ActivityMonitor.contains("/System/Applications/Utilities/Activity Monitor.app/Contents/MacOS/Activity Monitor"))
        #expect(!ActivityMonitor.contains("/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"))
        #expect(!ActivityMonitor.contains("/Applications/Activity Monitor.app/Contents/MacOS/Activity Monitor"))
        #expect(!ActivityMonitor.contains("/bin/kill"))
    }
}

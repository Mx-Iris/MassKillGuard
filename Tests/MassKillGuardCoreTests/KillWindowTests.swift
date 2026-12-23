import Darwin
@testable import MassKillGuardCore
import ProcessInformationCore
import System
import TestingSupport
import Testing

@Suite("Signals one by one")
struct KillWindowTests {
    private let policy = KillPolicy()

    private func target(_ number: Int, program: Int? = nil) -> KillTarget {
        .fixture(ProcessIdentifier(rawValue: pid_t(1000 + number)), FilePath("/usr/bin/tool-\(program ?? number)"))
    }

    @Test("the fifth program is spared, and so is everything after it")
    func limit() {
        var window = KillWindow()
        let verdicts = (0 ..< 40).map { index in
            // Eight programs, taking turns.
            window.verdict(adding: target(index, program: index % 8), from: [50], at: Double(index) / 1000, policy: policy).verdict
        }
        #expect(verdicts.prefix(4).allSatisfy { $0 == .allow })
        #expect(verdicts.dropFirst(4).allSatisfy { $0 != .allow })
    }

    @Test("trying again with new programs does not help, the script is the same")
    func script() {
        var window = KillWindow()
        var survivors = Set(0 ..< 40)
        for round in 0 ..< 10 {
            for index in survivors.sorted() {
                // A new kill and a new xargs in each round.
                let sources = [pid_t(100 + round), pid_t(200 + round), 50].map(ProcessIdentifier.init(rawValue:))
                let time = Double(round) * 0.5
                if window.verdict(adding: target(index, program: index % 8), from: sources, at: time, policy: policy).verdict == .allow {
                    survivors.remove(index)
                }
            }
        }
        #expect(survivors.count == 36)
    }

    @Test("a new process for each signal does not help, the parent is the same")
    func parent() {
        var window = KillWindow()
        let verdicts = (0 ..< 10).map { index in
            window.verdict(
                adding: target(index), from: [ProcessIdentifier(rawValue: pid_t(100 + index)), 50], at: 0, policy: policy
            ).verdict
        }
        #expect(verdicts.count { $0 == .allow } == 4)
    }

    @Test("sources do not add up")
    func sources() {
        var window = KillWindow()
        for index in 0 ..< 40 {
            let source = ProcessIdentifier(rawValue: pid_t(100 + index % 10))
            #expect(window.verdict(adding: target(index), from: [source], at: 0, policy: policy).verdict == .allow)
        }
    }

    @Test("what lies further apart than the window does not add up")
    func slow() {
        var window = KillWindow()
        for index in 0 ..< 40 {
            let time = Double(index) * 0.3
            #expect(window.verdict(adding: target(index), from: [50], at: time, policy: policy).verdict == .allow)
        }
    }

    @Test("a source that went too far has to be quiet before it may go on")
    func cooldown() {
        var window = KillWindow()
        for index in 0 ..< 5 {
            _ = window.verdict(adding: target(index), from: [50], at: 0, policy: policy)
        }
        // It keeps trying, so the time does not run out.
        for step in 1 ... 5 {
            #expect(window.verdict(adding: target(10 + step), from: [50], at: Double(step) * 0.9, policy: policy).verdict != .allow)
        }
        #expect(window.verdict(adding: target(20), from: [50], at: 6, policy: policy).verdict == .allow)
    }

    @Test("a second signal to the same process goes through")
    func repeated() {
        var window = KillWindow()
        for index in 0 ..< 5 {
            _ = window.verdict(adding: target(index), from: [50], at: 0, policy: policy)
        }
        #expect(window.verdict(adding: target(0), from: [50], at: 0.1, policy: policy).verdict == .allow)
        #expect(window.verdict(adding: target(4), from: [50], at: 0.1, policy: policy).verdict != .allow)
    }

    @Test("an exempt source may end anything until it is quiet")
    func exemption() {
        var window = KillWindow()
        window.exempt(50, at: 0)
        for index in 0 ..< 40 {
            #expect(window.verdict(adding: target(index), from: [50, 40], at: Double(index) * 0.5, policy: policy).verdict == .allow)
        }
        let later = (0 ..< 5).map { window.verdict(adding: target($0), from: [50, 40], at: 30, policy: policy).verdict }
        #expect(later.last != .allow)
    }

    @Test("an exempt source has time to start")
    func slowStart() {
        var window = KillWindow()
        window.exempt(50, at: 0)
        // Something else happens before the first signal.
        _ = window.verdict(adding: target(0), from: [60], at: 5, policy: policy)
        let verdicts = (0 ..< 10).map { window.verdict(adding: target($0), from: [50], at: 10, policy: policy).verdict }
        #expect(verdicts.allSatisfy { $0 == .allow })
    }

    @Test("an exemption in the middle of a series ends with it")
    func exemptionThatHasBegun() {
        var window = KillWindow()
        window.exempt(50, at: 0, hasBegun: true)
        let verdicts = (0 ..< 10).map { window.verdict(adding: target($0), from: [50], at: 5, policy: policy).verdict }
        #expect(verdicts.last != .allow)
    }

    @Test("quiet sources are forgotten")
    func memory() {
        var window = KillWindow()
        for index in 0 ..< 1000 {
            let source = ProcessIdentifier(rawValue: pid_t(100 + index))
            _ = window.verdict(adding: target(index), from: [source], at: Double(index), policy: policy)
        }
        #expect(window.sourceCount <= 2)
    }
}

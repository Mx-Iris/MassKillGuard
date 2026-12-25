import AppKit
import MassKillGuardApp
import System

/// Draws the interface into files without opening anything, with made-up data or
/// with the events of a log. It neither talks to the extension nor asks the system
/// for anything.
///
/// The pictures show what is where. Glass, shadows and the like only exist on a
/// real screen.
struct InterfaceRenderer {
    private struct Scene {
        var name: String
        var status: GuardStatus?
        /// Brings the extension as far as the picture needs it.
        var bundledVersion: String? = "2026.1224.2105"
        var activate: (inout ExtensionActivation) -> Void = { _ in }
        var notificationPermission = NotificationPermission.undecided
        var events = InterfaceRenderer.events
        /// The place of the selected event in the list.
        var selection: Int?
        var filter = EventListModel.Filter.all
        /// Whether the user has asked for the events although the guard does not run.
        var prefersEvents = false
        /// What waits for the password.
        var pendingRequest: GuardRequest?
        /// An event from a notification that the log does not have any more.
        var missingEvent: LoggedEvent?
    }

    /// Something that the settings window can show.
    private struct SettingsScene {
        var name: String
        var status: GuardStatus?
        var pendingRequest: GuardRequest?
        /// Settings that somebody else puts in place after the user has edited.
        var laterStatus: GuardStatus?
        var loginItem = SettingsModel.LoginItem.on
        /// What the user enters.
        var edit: (SettingsModel) -> Void = { _ in }
    }

    /// Everything that a window needs.
    private struct Models {
        let store: EventStore
        let guardModel: GuardModel
        let eventListModel: EventListModel
        let windowModel: MainWindowModel

        /// - Parameters:
        ///   - log: Is only read when somebody asks the store to.
        ///   - now: The time that the pictures show.
        init(log: URL = URL(filePath: "/dev/null"), now: Date = InterfaceRenderer.now) {
            store = EventStore(url: log)
            guardModel = GuardModel(connection: GuardConnection(), eventStore: store, now: { now })
            eventListModel = EventListModel(store: store)
            windowModel = MainWindowModel(guardModel: guardModel)
        }

        init(for scene: Scene) {
            self.init()
            store.show(scene.events)
            guardModel.show(scene.status, pendingRequest: scene.pendingRequest)
            eventListModel.filter = scene.filter
            eventListModel.select(scene.selection.map { eventListModel.entries[$0] })
            if scene.prefersEvents {
                windowModel.showEvents()
            }
        }

        /// Looks for an event that is not there, which takes a moment.
        func show(missingEvent: LoggedEvent) throws {
            eventListModel.show(missingEvent)
            let deadline = Date(timeIntervalSinceNow: 5)
            while !eventListModel.isWantedEventMissing {
                guard Date.now < deadline else {
                    throw RenderingError(errorDescription: "Nobody has noticed that an event is not in the log.")
                }
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
            }
        }
    }

    private struct RenderingError: LocalizedError {
        var errorDescription: String?
    }

    private static let appearances: [(name: String, appearance: NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
    /// So that everything looks the same each time.
    private static let now = Date(timeIntervalSince1970: 1_798_120_800)

    private let directory: URL

    /// - Parameter directory: Is made when it does not exist.
    init(directory: URL) {
        self.directory = directory
    }

    func render() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for scene in Self.scenes {
            let models = Models(for: scene)
            if let missingEvent = scene.missingEvent {
                try models.show(missingEvent: missingEvent)
            }
            var activation = ExtensionActivation(bundledVersion: scene.bundledVersion.flatMap(ExtensionVersion.init))
            scene.activate(&activation)
            let setupModel = SetupModel(guardModel: models.guardModel) { activation }
            setupModel.notificationPermission = scene.notificationPermission
            try write(Data(Self.menuText(for: models.guardModel).utf8), to: "menu-\(scene.name).txt")
            try writePictures(of: models, setupModel: setupModel, named: "window-\(scene.name)")
        }
        for scene in Self.settingsScenes {
            try writePictures(of: scene)
        }
        for (name, event) in Self.notifiedEvents {
            try write(Data(Self.notificationText(about: event).utf8), to: "notification-\(name).txt")
        }
        for (name, appearance) in Self.appearances {
            try write(Self.statusItemPicture(appearance: appearance), to: "status-item-\(name).png")
        }
        try checkScrolling()
        try checkBottomBar()
        try checkProtectedApps()
        try checkSettingsWindowHeight()
    }

    /// Draws the events of a real log, with the latest one selected.
    func render(_ reader: EventLogReader) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let models = Models(now: Date())
        models.store.show(reader.events().reversed())
        models.eventListModel.select(models.eventListModel.entries.first)
        let setupModel = SetupModel(guardModel: models.guardModel) { ExtensionActivation(bundledVersion: nil) }
        try writePictures(of: models, setupModel: setupModel, named: "log")
    }

    private func writePictures(of models: Models, setupModel: SetupModel, named name: String) throws {
        for (appearanceName, appearance) in Self.appearances {
            let controller = Self.makeWindowController(models, setupModel: setupModel)
            try write(Self.picture(of: controller.window, appearance: appearance), to: "\(name)-\(appearanceName).png")
        }
    }

    private func writePictures(of scene: SettingsScene) throws {
        for (appearanceName, appearance) in Self.appearances {
            let controller = Self.makeSettingsWindowController(for: scene).controller
            try write(Self.picture(of: controller.window, appearance: appearance), to: "settings-\(scene.name)-\(appearanceName).png")
        }
    }

    private func write(_ data: Data, to name: String) throws {
        try data.write(to: directory.appending(path: name))
    }

    // MARK: - Made-up data

    private static var scenes: [Scene] {
        [
            Scene(name: "protecting", status: status(.enforce), notificationPermission: .allowed),
            Scene(name: "protecting-without-events", status: status(.enforce), events: []),
            Scene(name: "observing", status: status(.observe)),
            Scene(name: "paused", status: status(.enforce, pausedUntil: now + 900), notificationPermission: .allowed),
            Scene(
                name: "settings-problem", status: status(.observe, problem: "The file is not valid JSON."),
                notificationPermission: .allowed
            ),
            Scene(name: "allowed", status: status(.enforce, nextKillAllowedUntil: now + 47), notificationPermission: .allowed),
            Scene(name: "waiting", status: status(.enforce), notificationPermission: .allowed, pendingRequest: .allowNextKill),
            Scene(name: "not-running", activate: { $0.needsApproval() }),
            Scene(name: "not-running-installing", activate: { _ = $0.needsActivation(given: []) }, events: []),
            Scene(name: "not-running-turned-off", activate: { $0.activationHasFinished(needsRestart: false) }),
            Scene(name: "not-running-failed", activate: { $0.activationHasFailed(.other(reason: "The disk is full.")) }),
            Scene(name: "not-running-debug", bundledVersion: nil),
            Scene(name: "not-running-events", activate: { $0.needsApproval() }, selection: 0, prefersEvents: true),
            Scene(name: "launch-event", status: status(.enforce), notificationPermission: .allowed, selection: 0),
            Scene(name: "signal-event", status: status(.observe), notificationPermission: .allowed, selection: 1),
            Scene(name: "long-command", status: status(.enforce), notificationPermission: .allowed, selection: 5),
            Scene(
                name: "no-matches", status: status(.enforce), notificationPermission: .allowed, events: Array(events.prefix(1)),
                filter: .letGo
            ),
            Scene(name: "missing-event", status: status(.enforce), notificationPermission: .allowed, missingEvent: notifiedEvents[3].event),
        ]
    }

    /// What notifications have to tell about.
    private static var notifiedEvents: [(name: String, event: LoggedEvent)] {
        var withoutPane = events[0]
        withoutPane.herdrPane = nil
        withoutPane.workingDirectory = NSHomeDirectory() + "/Project"
        var withLongDirectory = withoutPane
        withLongDirectory.workingDirectory = "/Volumes/Repositories/" + Array(repeating: "directory", count: 12).joined(separator: "/")
        var withoutPlace = withoutPane
        withoutPlace.workingDirectory = nil
        withoutPlace.ancestors = []
        var withOneProgram = events[0]
        withOneProgram.commandLine = ["killall", "node"]
        withOneProgram.programs = ["/opt/homebrew/bin/node": 1]
        var protectedFromCommand = events[0]
        protectedFromCommand.commandLine = ["pkill", "-f", "Xcode"]
        protectedFromCommand.reason = "protectedProgram(/Applications/Xcode.app)"
        protectedFromCommand.programs = ["/Applications/Xcode.app": 12, "/usr/bin/tail": 2]
        var protectedFromSignal = events[4]
        protectedFromSignal.commandLine = ["kill", "4711"]
        protectedFromSignal.reason = "protectedProgram(/Applications/Xcode.app)"
        protectedFromSignal.programs = ["/Applications/Xcode.app": 1]
        return [
            ("launch", events[0]), ("signal", events[4]), ("long-command", events[5]), ("one-program", withOneProgram),
            ("without-pane", withoutPane), ("long-directory", withLongDirectory), ("without-place", withoutPlace),
            ("protected-launch", protectedFromCommand), ("protected-signal", protectedFromSignal),
        ]
    }

    private static var settingsScenes: [SettingsScene] {
        let edit: (SettingsModel) -> Void = { settingsModel in
            settingsModel.signalMode = .enforce
            settingsModel[.programLimit] = "8"
            settingsModel[.protectedCommands] = "herdr server, 'my program' run"
        }
        return [
            SettingsScene(name: "unchanged", status: status(.observe)),
            SettingsScene(name: "changed", status: status(.observe), loginItem: .off, edit: edit),
            SettingsScene(name: "invalid", status: status(.observe)) { settingsModel in
                settingsModel[.programLimit] = "-3"
                settingsModel[.windowSeconds] = "soon"
                settingsModel[.protectedCommands] = "herdr server, 'my program run"
            },
            SettingsScene(
                name: "changed-elsewhere", status: status(.observe), laterStatus: status(.enforce, programLimit: 12), edit: edit
            ),
            SettingsScene(name: "broken-file", status: status(.observe, problem: """
            /Library/Application Support/MassKillGuard/Configuration.json cannot be understood. The given data was not valid JSON. \
            Unexpected character '}' around line 4, column 1.
            """)),
            SettingsScene(name: "not-running", loginItem: .needsApproval),
            SettingsScene(
                name: "waiting", status: status(.observe, protectedApps: someProtectedApps),
                pendingRequest: .apply(GuardConfiguration()), edit: edit
            ),
            SettingsScene(name: "protected-apps", status: status(.observe, protectedApps: someProtectedApps)),
            SettingsScene(name: "protected-apps-missing", status: status(.observe, protectedApps: [
                ProtectedApp(path: "/System/Applications/Calculator.app"),
                ProtectedApp(path: "/Applications/Notes+.app"),
                // Only a symbolic link is there.
                ProtectedApp(path: "/Applications/Safari.app"),
            ])),
            SettingsScene(name: "protected-apps-many", status: status(.observe, protectedApps: manyProtectedApps)),
        ]
    }

    /// Apps that every Mac has.
    private static let someProtectedApps = [
        ProtectedApp(path: "/System/Applications/Calculator.app"),
        ProtectedApp(path: "/System/Applications/Utilities/Terminal.app", scope: .allProcesses),
    ]
    /// More than the list has room for, in the order in which it shows them.
    private static let manyProtectedApps = [
        "Calculator", "Calendar", "Chess", "Dictionary", "Mail", "Notes", "Preview", "TextEdit",
    ].map { ProtectedApp(path: FilePath("/System/Applications/\($0).app")) }

    private static func status(
        _ mode: GuardConfiguration.SignalMode, programLimit: Int = 5, protectedApps: [ProtectedApp] = [],
        pausedUntil: Date? = nil, nextKillAllowedUntil: Date? = nil, problem: String? = nil
    ) -> GuardStatus {
        var configuration = GuardConfiguration()
        configuration.signalMode = mode
        configuration.policy.programLimit = programLimit
        configuration.policy.protectedApps = protectedApps
        return GuardStatus(
            build: "2026.1224.2105", startDate: now - 7200, configuration: configuration, configurationProblem: problem,
            pausedUntil: pausedUntil, nextKillAllowedUntil: nextKillAllowedUntil
        )
    }

    private static var events: [LoggedEvent] {
        func event(
            _ age: TimeInterval, _ outcome: LoggedEvent.Outcome, _ commandLine: [String], _ programs: [String: Int],
            layer: LoggedEvent.Layer = .launch
        ) -> LoggedEvent {
            LoggedEvent(
                date: now - age, layer: layer, outcome: outcome,
                reason: "manyPrograms(\(layer == .launch ? programs.count : 5))", commandLine: commandLine, user: 501,
                workingDirectory: "/Users/me/Project", herdrPane: "w2A:p1",
                ancestors: [
                    "/bin/zsh", "/Users/me/.local/share/claude/versions/2.1.14", "/bin/zsh", "/opt/homebrew/bin/herdr", "/sbin/launchd",
                ],
                programs: programs
            )
        }
        let apps = [
            "/Applications/Xcode.app": 12, "/Users/me/.local/share/claude/versions/2.1.14": 9, "/Applications/Safari.app": 7,
            "/usr/libexec/a-program-with-quite-a-long-name/that-is-somewhere/deep-inside-of-many-directories/helper": 2,
        ]
        let manyPrograms = apps.merging((1 ... 37).map { ("/usr/libexec/helper-\($0)", $0 == 1 ? 194 : 1) }, uniquingKeysWith: +)
        let somePrograms = apps.merging((1 ... 2).map { ("/usr/bin/tool-\($0)", 1) }, uniquingKeysWith: +)
        let loop = "for process in $(pgrep -f swift); do\n    kill -9 $process\ndone"
        return [
            event(20, .stopped, ["pkill", "-f", "cat", "-u", "me"], manyPrograms),
            event(130, .observed, ["/bin/zsh", "-c", loop], somePrograms, layer: .signal),
            event(5000, .allowed, ["killall", "-9", "node"], somePrograms),
            event(9000, .paused, ["pkill", "-f", "dummy-"], somePrograms),
            event(200_000, .stopped, ["pkill", "-9", "-f", "python"], somePrograms, layer: .signal),
            event(200_060, .stopped, ["/bin/zsh", "-c"] + [Array(repeating: loop, count: 12).joined(separator: "\n")], somePrograms),
        ]
    }

    // MARK: - Pictures

    private static func makeWindowController(_ models: Models, setupModel: SetupModel) -> MainWindowController {
        MainWindowController(
            guardModel: models.guardModel, setupModel: setupModel, eventListModel: models.eventListModel,
            windowModel: models.windowModel, requestPresenter: RequestPresenter(guardModel: models.guardModel)
        ) { _ in }
    }

    /// - Parameter screen: What the window has to fit. Nothing limits it otherwise, so
    ///   that the pictures do not depend on the real screen.
    private static func makeSettingsWindowController(
        for scene: SettingsScene, screen: SettingsWindowPlacement.Screen? = nil
    ) -> (controller: SettingsWindowController, settingsModel: SettingsModel) {
        let models = Models()
        models.guardModel.show(scene.status)
        let version = ExtensionVersion("2026.1224.2105")
        var activation = ExtensionActivation(bundledVersion: version)
        activation.activationHasFinished(needsRestart: false)
        let settingsModel = SettingsModel(guardModel: models.guardModel) { [activation] in activation }
        settingsModel.loginItem = scene.loginItem
        scene.edit(settingsModel)
        models.guardModel.show(scene.laterStatus ?? scene.status, pendingRequest: scene.pendingRequest)
        let controller = SettingsWindowController(settingsModel: settingsModel, actions: SettingsViewController.Actions(
            showSetup: {}, showFile: {}, setOpensAtLogin: { _ in }, openLoginItemSettings: {}, removeExtension: {}
        )) { _ in screen }
        return (controller, settingsModel)
    }

    private static func picture(of window: NSWindow?, appearance: NSAppearance.Name) throws -> Data {
        guard let window, let frameView = window.contentView?.superview else {
            throw RenderingError(errorDescription: "There is no window.")
        }
        window.appearance = NSAppearance(named: appearance)
        window.layoutIfNeeded()
        guard let representation = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else {
            throw RenderingError(errorDescription: "There is no picture of the window.")
        }
        // A table can make its rows as late as when it is drawn, so only the second
        // time is sure to have them.
        for _ in 1 ... 2 {
            frameView.cacheDisplay(in: frameView.bounds, to: representation)
            window.layoutIfNeeded()
        }
        try checkRows(in: frameView)
        let image = NSImage(size: frameView.bounds.size)
        image.addRepresentation(representation)
        return picture(size: frameView.bounds.size, appearance: appearance, background: .windowBackgroundColor) {
            draw(image, in: frameView.bounds)
        }
    }

    /// Makes sure that every table has the rows that should be visible. A picture
    /// does not say that some are missing.
    private static func checkRows(in view: NSView) throws {
        guard !view.isHiddenOrHasHiddenAncestor else {
            return
        }
        if let tableView = view as? NSTableView, tableView.numberOfRows > 0, !tableView.visibleRect.isEmpty {
            let rows = tableView.box.visibleRowIndexes
            let missingRows = rows.filter { row in
                guard tableView.rowView(atRow: row, makeIfNecessary: false)?.superview != nil,
                      let cellView = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) else {
                    return true
                }
                // Its column may not have become as wide as the table.
                return cellView.frame.isEmpty || cellView.frame.width < tableView.visibleRect.width / 2
            }
            guard !rows.isEmpty, missingRows.isEmpty else {
                throw RenderingError(errorDescription: """
                \(tableView.accessibilityLabel() ?? "A table") lacks \(missingRows.count) of \(rows.count) visible rows.
                """)
            }
        }
        try view.subviews.forEach(checkRows)
    }

    /// All states next to each other, as large as in a menu bar and once more
    /// much larger.
    private static func statusItemPicture(appearance: NSAppearance.Name) -> Data {
        let states: [(state: GuardModel.State?, isNextKillAllowed: Bool)] = [
            (.protecting, false), (.observing, false), (.paused(until: now), false), (.notRunning, false), (nil, false), (.protecting, true),
        ]
        let color: NSColor = appearance == .darkAqua ? .white : .black
        return picture(
            size: NSSize(width: 80 * states.count, height: 110), appearance: appearance, background: .underPageBackgroundColor
        ) {
            for (index, (state, isNextKillAllowed)) in states.enumerated() {
                for (pointSize, centerY) in [(15.0, 85.0), (40.0, 40.0)] {
                    let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
                        .applying(.preferringMonochrome())
                    guard let image = state.image(isNextKillAllowed: isNextKillAllowed, description: "")?.withSymbolConfiguration(configuration) else {
                        continue
                    }
                    // Like the menu bar, which keeps the holes. A palette of a
                    // single colour would fill them.
                    let tintedImage = NSImage(size: image.size, flipped: false) { frame in
                        image.draw(in: frame)
                        color.setFill()
                        frame.fill(using: .sourceAtop)
                        return true
                    }
                    let origin = NSPoint(
                        x: 80 * Double(index) + 40 - image.size.width / 2, y: centerY - image.size.height / 2
                    )
                    draw(tintedImage, in: NSRect(origin: origin, size: image.size))
                }
            }
        }
    }

    /// Draws an image the right way up, although the renderer begins at the top.
    private static func draw(_ image: NSImage, in frame: NSRect) {
        image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private static func picture(
        size: NSSize, appearance: NSAppearance.Name, background: NSColor, draw: () -> Void
    ) -> Data {
        let format = NSGraphicsImageRendererFormat()
        format.scale = 2
        return NSGraphicsImageRenderer(size: size, format: format).pngData { _ in
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                background.setFill()
                NSRect(origin: .zero, size: size).fill()
                draw()
            }
        }
    }

    // MARK: - Scrolling

    /// Makes sure that nothing moves in the list when new events come, unless it is
    /// at its top. No picture shows that, and nobody scrolls in a check.
    private func checkScrolling() throws {
        let log = directory.appending(path: "scrolling.jsonl")
        defer { try? FileManager.default.removeItem(at: log) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func add(_ count: Int) throws {
            let lines = try (0 ..< count).map { try encoder.encode(Self.events[$0 % Self.events.count]) + Data("\n".utf8) }
            try (((try? Data(contentsOf: log)) ?? Data()) + Data(lines.joined())).write(to: log)
        }

        try add(200)
        let models = Models(log: log)
        let setupModel = SetupModel(guardModel: models.guardModel) { ExtensionActivation(bundledVersion: nil) }
        let controller = Self.makeWindowController(models, setupModel: setupModel)
        guard let window = controller.window, let splitViewController = controller.contentViewController as? MainSplitViewController,
              let scrollView = splitViewController.eventListViewController.tableView.enclosingScrollView else {
            throw RenderingError(errorDescription: "There is no list.")
        }
        let tableView = splitViewController.eventListViewController.tableView
        /// Reads the log until the list has that many rows.
        func waitForRows(_ count: Int) throws {
            models.eventListModel.load()
            let deadline = Date(timeIntervalSinceNow: 5)
            while tableView.numberOfRows != count {
                guard Date.now < deadline else {
                    throw RenderingError(errorDescription: "The list has \(tableView.numberOfRows) rows and not \(count).")
                }
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
            }
            window.layoutIfNeeded()
        }
        func position(ofRow row: Int) -> CGFloat {
            tableView.convert(tableView.rect(ofRow: row), to: nil).minY
        }

        try waitForRows(200)
        tableView.selectRowIndexes([32], byExtendingSelection: false)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: tableView.rect(ofRow: 30).minY + 7 - scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        window.layoutIfNeeded()
        let positionBefore = position(ofRow: 32)
        try add(3)
        try waitForRows(203)
        guard tableView.selectedRow == 35 else {
            throw RenderingError(errorDescription: "Row \(tableView.selectedRow) is selected and not 35.")
        }
        guard abs(position(ofRow: 35) - positionBefore) < 1 else {
            throw RenderingError(errorDescription: "The list has moved by \(position(ofRow: 35) - positionBefore) points.")
        }

        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        try add(1)
        try waitForRows(204)
        guard abs(scrollView.contentView.bounds.minY + scrollView.contentInsets.top) < 1 else {
            throw RenderingError(errorDescription: "The list does not show the new event at its top.")
        }
    }

    /// Makes sure that the events do not show through the bar at the bottom of the
    /// list. The other pictures have too few of them to go behind it.
    private func checkBottomBar() throws {
        let models = Models()
        models.store.show((0 ..< 60).map { Self.events[$0 % Self.events.count] })
        models.guardModel.show(Self.status(.enforce))
        let setupModel = SetupModel(guardModel: models.guardModel) { ExtensionActivation(bundledVersion: nil) }
        setupModel.notificationPermission = .undecided
        for (name, appearance) in Self.appearances {
            let controller = Self.makeWindowController(models, setupModel: setupModel)
            guard let window = controller.window, let frameView = window.contentView?.superview,
                  let splitViewController = controller.contentViewController as? MainSplitViewController,
                  let scrollView = splitViewController.eventListViewController.tableView.enclosingScrollView,
                  let bar = splitViewController.splitViewItems[0].bottomAlignedAccessoryViewControllers.first?.view else {
                throw RenderingError(errorDescription: "There is no bar under the list.")
            }
            // Half a row further, whatever is behind the bar is somewhere else.
            let pictures = try [10, 10.5].map { rows in
                window.layoutIfNeeded()
                let tableView = splitViewController.eventListViewController.tableView
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: rows * tableView.rowHeight))
                scrollView.reflectScrolledClipView(scrollView.contentView)
                try write(Self.picture(of: window, appearance: appearance), to: "bottom-bar-\(name).png")
                let frame = bar.convert(bar.bounds, to: frameView)
                guard !bar.isHiddenOrHasHiddenAncestor, !frame.isEmpty,
                      let representation = frameView.bitmapImageRepForCachingDisplay(in: frame) else {
                    throw RenderingError(errorDescription: "The bar under the list does not show.")
                }
                frameView.cacheDisplay(in: frame, to: representation)
                return representation.tiffRepresentation
            }
            guard pictures[0] == pictures[1] else {
                throw RenderingError(errorDescription: "The events show through the bar under the list.")
            }
        }
    }

    // MARK: - Protected apps

    /// Makes sure that a long list of protected apps scrolls instead of making the
    /// window higher, and that editing it does not lose the user's place.
    private func checkProtectedApps() throws {
        let heights = try [[], Self.manyProtectedApps].map { apps in
            let scene = SettingsScene(name: "", status: Self.status(.observe, protectedApps: apps))
            let controller = Self.makeSettingsWindowController(for: scene).controller
            guard let window = controller.window else {
                throw RenderingError(errorDescription: "There is no settings window.")
            }
            window.layoutIfNeeded()
            return window.frame.height
        }
        guard heights[0] == heights[1] else {
            throw RenderingError(errorDescription: """
            The settings window is \(heights[0]) points high without protected apps and \(heights[1]) with many.
            """)
        }

        let scene = SettingsScene(name: "", status: Self.status(.observe, protectedApps: Self.manyProtectedApps))
        let (controller, settingsModel) = Self.makeSettingsWindowController(for: scene)
        // Drawing makes the rows.
        _ = try Self.picture(of: controller.window, appearance: .aqua)
        guard let settingsViewController = controller.contentViewController as? SettingsViewController else {
            throw RenderingError(errorDescription: "There is no list of protected apps.")
        }
        let listViewController = settingsViewController.protectedAppsViewController
        let tableView = listViewController.tableView
        let apps = settingsModel.protectedApps
        guard let scrollView = tableView.enclosingScrollView, tableView.numberOfRows == apps.count,
              tableView.frame.height > scrollView.contentView.bounds.height else {
            throw RenderingError(errorDescription: "The list of protected apps does not scroll.")
        }

        tableView.selectRowIndexes([1], byExtendingSelection: false)
        let cellView = tableView.view(atColumn: 0, row: 1, makeIfNecessary: false)
        settingsModel.setScope(.allProcesses, of: apps[1])
        listViewController.refresh()
        guard cellView != nil, tableView.view(atColumn: 0, row: 1, makeIfNecessary: false) === cellView,
              tableView.selectedRowIndexes == [1] else {
            throw RenderingError(errorDescription: "Choosing other processes of an app has made its row anew.")
        }
        listViewController.removeSelectedApps()
        guard tableView.numberOfRows == apps.count - 1, tableView.selectedRowIndexes == [1] else {
            throw RenderingError(errorDescription: "The app after the one that was removed is not selected.")
        }
        settingsModel.removeProtectedApps([apps[0]])
        listViewController.refresh()
        guard tableView.selectedRowIndexes == [0] else {
            throw RenderingError(errorDescription: "Another app is selected after one above it was removed.")
        }
        // The one that is selected, but not by the user with the button or the key.
        settingsModel.removeProtectedApps([apps[2]])
        listViewController.refresh()
        guard tableView.numberOfRows == apps.count - 3, tableView.selectedRowIndexes.isEmpty else {
            throw RenderingError(errorDescription: "An app is selected that the user has not chosen, after another one has gone.")
        }
    }

    /// Makes sure that the settings window does not leave a small screen, where all of
    /// it can be reached by scrolling, and that nothing scrolls where there is room.
    private func checkSettingsWindowHeight() throws {
        let scenes = Self.settingsScenes.filter { ["unchanged", "changed-elsewhere", "not-running"].contains($0.name) }
        for scene in scenes {
            for smallHeight in [420, nil] as [CGFloat?] {
                let screen = smallHeight.map { height in
                    let frame = NSRect(x: 0, y: 0, width: 1280, height: height)
                    return SettingsWindowPlacement.Screen(frame: frame, visibleFrame: frame)
                }
                let controller = Self.makeSettingsWindowController(for: scene, screen: screen).controller
                guard let window = controller.window,
                      let viewController = controller.contentViewController as? SettingsViewController else {
                    throw RenderingError(errorDescription: "There is no settings window.")
                }
                window.layoutIfNeeded()
                try check(viewController, in: window, named: scene.name, availableHeight: smallHeight ?? .greatestFiniteMagnitude)
            }
        }
    }

    private func check(
        _ viewController: SettingsViewController, in window: NSWindow, named name: String, availableHeight: CGFloat
    ) throws {
        let scrollView = viewController.scrollView
        let clipView = scrollView.contentView
        guard let documentView = scrollView.documentView, window.frame.height <= availableHeight else {
            throw RenderingError(errorDescription: """
            The settings window “\(name)” is \(window.frame.height) points high where there are \(availableHeight).
            """)
        }
        let hiddenHeight = documentView.frame.height - clipView.bounds.height
        let fullHeight = viewController.fullSize.height
        if viewController.view.frame.height == fullHeight {
            guard abs(hiddenHeight) < 1 else {
                throw RenderingError(errorDescription: """
                The settings window “\(name)” shows everything, but its content is \(hiddenHeight) points higher than what scrolls it.
                """)
            }
            return
        }
        guard availableHeight < fullHeight + window.frame.height - viewController.view.frame.height else {
            throw RenderingError(errorDescription: """
            The settings window “\(name)” has room for \(fullHeight) points and shows \(viewController.view.frame.height).
            """)
        }
        // What the window lacks is all there is to scroll.
        guard abs(hiddenHeight - (fullHeight - viewController.view.frame.height)) < 1 else {
            throw RenderingError(errorDescription: """
            In the settings window “\(name)” \(hiddenHeight) points can be scrolled. It needs \(fullHeight) points and shows \
            \(viewController.view.frame.height).
            """)
        }
        var end = clipView.bounds
        end.origin.y = documentView.frame.height
        clipView.scroll(to: clipView.constrainBoundsRect(end).origin)
        scrollView.reflectScrolledClipView(clipView)
        window.layoutIfNeeded()
        // The document begins at its bottom, unlike the view around it.
        guard abs(documentView.visibleRect.minY - documentView.bounds.minY) < 1 else {
            throw RenderingError(errorDescription: """
            The settings window “\(name)” does not scroll to its end. It shows \(documentView.visibleRect) of \(documentView.bounds).
            """)
        }
        // Compares where the button is, and not its `visibleRect`: since macOS 14 that can
        // be larger than the bounds of a view, because views do not clip any more.
        let (view, button) = (viewController.view, viewController.applyButton)
        let buttonFrame = button.convert(button.bounds, to: view)
        let scrollingFrame = scrollView.convert(scrollView.bounds, to: view)
        guard button.isHiddenOrHasHiddenAncestor
            || !buttonFrame.isEmpty && view.bounds.contains(buttonFrame) && !scrollingFrame.intersects(buttonFrame) else {
            throw RenderingError(errorDescription: """
            The settings window “\(name)” does not show how to apply them. The window is \(window.frame.height) points high, the \
            button is at \(buttonFrame) in \(view.bounds), and what scrolls is at \(scrollingFrame).
            """)
        }
    }

    // MARK: - Notifications

    /// A notification as text, because only the system can draw one.
    private static func notificationText(about event: LoggedEvent) -> String {
        let notification = EventNotification(about: event)
        return """
        \(notification.title)
        ---
        \(notification.body)
        ---
        \(EventNotification.Action.allCases.map { "[\($0.title)]" }.joined(separator: " "))

        """
    }

    // MARK: - The menu

    /// The menu as text, because only the system can draw one.
    private static func menuText(for guardModel: GuardModel) -> String {
        let menu = NSMenu()
        let actions = StatusItemController.Actions(showEvents: {}, showEvent: { _ in }, showSetup: {}, showSettings: {})
        let requestMenu = RequestMenu(guardModel: guardModel, presenter: RequestPresenter(guardModel: guardModel))
        StatusItemController(guardModel: guardModel, requestMenu: requestMenu, actions: actions).menuNeedsUpdate(menu)
        return text(of: menu, indentation: "")
    }

    private static func text(of menu: NSMenu, indentation: String) -> String {
        menu.items.map { item in
            guard !item.isSeparatorItem else {
                return indentation + "---\n"
            }
            var line = indentation + item.title
            if let badge = item.badge?.stringValue {
                line += "  [\(badge)]"
            }
            if !item.isEnabled {
                line += "  (disabled)"
            } else if !item.hasSubmenu, item.action == nil {
                line += "  (does nothing)"
            }
            return line + "\n" + (item.submenu.map { text(of: $0, indentation: indentation + "    ") } ?? "")
        }.joined()
    }
}

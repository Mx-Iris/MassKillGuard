import AppKit
import MassKillGuardApp

/// Draws the interface into files, with made-up data and without opening
/// anything. It neither talks to the extension nor asks the system for anything.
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
        var hasEvents = true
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
            let guardModel = Self.makeGuardModel(for: scene)
            try write(Data(Self.menuText(for: guardModel).utf8), to: "menu-\(scene.name).txt")
            for (name, appearance) in Self.appearances {
                try write(Self.windowPicture(of: scene, guardModel: guardModel, appearance: appearance), to: "window-\(scene.name)-\(name).png")
            }
        }
        for (name, appearance) in Self.appearances {
            try write(Self.statusItemPicture(appearance: appearance), to: "status-item-\(name).png")
        }
    }

    private func write(_ data: Data, to name: String) throws {
        try data.write(to: directory.appending(path: name))
    }

    // MARK: - Made-up data

    private static var scenes: [Scene] {
        [
            Scene(name: "protecting", status: status(.enforce), notificationPermission: .allowed),
            Scene(name: "protecting-without-events", status: status(.enforce), hasEvents: false),
            Scene(name: "observing", status: status(.observe)),
            Scene(name: "paused", status: status(.enforce, pausedUntil: now + 900), notificationPermission: .allowed),
            Scene(
                name: "settings-problem", status: status(.observe, problem: "The file is not valid JSON."),
                notificationPermission: .allowed
            ),
            Scene(name: "not-running", activate: { $0.needsApproval() }),
            Scene(name: "not-running-installing", activate: { _ = $0.needsActivation(given: []) }, hasEvents: false),
            Scene(name: "not-running-turned-off", activate: { $0.activationHasFinished(needsRestart: false) }),
            Scene(name: "not-running-failed", activate: { $0.activationHasFailed(.other(reason: "The disk is full.")) }),
            Scene(name: "not-running-debug", bundledVersion: nil),
        ]
    }

    private static func status(
        _ mode: GuardConfiguration.SignalMode, pausedUntil: Date? = nil, problem: String? = nil
    ) -> GuardStatus {
        var configuration = GuardConfiguration()
        configuration.signalMode = mode
        return GuardStatus(
            build: "2026.1224.2105", startDate: now - 7200, configuration: configuration, configurationProblem: problem,
            pausedUntil: pausedUntil
        )
    }

    private static var events: [LoggedEvent] {
        func event(
            _ age: TimeInterval, _ outcome: LoggedEvent.Outcome, _ commandLine: [String], _ programs: [String: Int]
        ) -> LoggedEvent {
            LoggedEvent(
                date: now - age, layer: .launch, outcome: outcome, reason: "", commandLine: commandLine, user: 501,
                workingDirectory: nil, herdrPane: nil, ancestors: [], programs: programs
            )
        }
        let manyPrograms = Dictionary(uniqueKeysWithValues: (1 ... 41).map { ("/Applications/\($0).app", $0 == 1 ? 220 : 1) })
        return [
            event(20, .stopped, ["pkill", "-f", "cat", "-u", "me"], manyPrograms),
            event(130, .observed, ["/bin/zsh", "-c", "for process in $(pgrep -f swift); do kill -9 $process; done"], ["a": 5, "b": 2]),
            event(5000, .allowed, ["killall", "-9", "node"], ["a": 12]),
            event(9000, .paused, ["pkill", "-f", "dummy-"], ["a": 3, "b": 3, "c": 1]),
            event(200_000, .stopped, ["pkill", "-9", "-f", "python"], ["a": 30, "b": 3]),
        ]
    }

    private static func makeGuardModel(for scene: Scene) -> GuardModel {
        let guardModel = GuardModel(connection: GuardConnection(), now: { now })
        guardModel.show(scene.status, recentEvents: scene.hasEvents ? events : [])
        return guardModel
    }

    // MARK: - Pictures

    private static func windowPicture(
        of scene: Scene, guardModel: GuardModel, appearance: NSAppearance.Name
    ) throws -> Data {
        var activation = ExtensionActivation(bundledVersion: scene.bundledVersion.flatMap(ExtensionVersion.init))
        scene.activate(&activation)
        let setupModel = SetupModel(guardModel: guardModel) { activation }
        setupModel.notificationPermission = scene.notificationPermission
        let controller = MainWindowController(guardModel: guardModel, setupModel: setupModel) { _ in }
        guard let window = controller.window, let frameView = window.contentView?.superview else {
            throw RenderingError(errorDescription: "There is no window.")
        }
        window.appearance = NSAppearance(named: appearance)
        window.layoutIfNeeded()
        guard let representation = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else {
            throw RenderingError(errorDescription: "There is no picture of the window.")
        }
        frameView.cacheDisplay(in: frameView.bounds, to: representation)
        let image = NSImage(size: frameView.bounds.size)
        image.addRepresentation(representation)
        return picture(size: frameView.bounds.size, appearance: appearance, background: .windowBackgroundColor) {
            draw(image, in: frameView.bounds)
        }
    }

    /// All states next to each other, as large as in a menu bar and once more
    /// much larger.
    private static func statusItemPicture(appearance: NSAppearance.Name) -> Data {
        let states: [GuardModel.State?] = [.protecting, .observing, .paused(until: now), .notRunning, nil]
        let color: NSColor = appearance == .darkAqua ? .white : .black
        return picture(
            size: NSSize(width: 80 * states.count, height: 110), appearance: appearance, background: .underPageBackgroundColor
        ) {
            for (index, state) in states.enumerated() {
                for (pointSize, centerY) in [(15.0, 85.0), (40.0, 40.0)] {
                    let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
                        .applying(.preferringMonochrome())
                    guard let image = state.image(description: "")?.withSymbolConfiguration(configuration) else {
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

    // MARK: - The menu

    /// The menu as text, because only the system can draw one.
    private static func menuText(for guardModel: GuardModel) -> String {
        let menu = NSMenu()
        StatusItemController(guardModel: guardModel, showWindow: {}).menuNeedsUpdate(menu)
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

import CoreGraphics
import MassKillGuardAppCore
import Testing

@Suite("Where the settings window goes")
struct SettingsWindowPlacementTests {
    typealias Screen = SettingsWindowPlacement.Screen

    /// What the window needs to show everything.
    static let fullHeight: CGFloat = 866

    /// The Dock is on the lower one, the menu bar on both.
    static let lowScreen = Screen(
        frame: CGRect(x: 0, y: 0, width: 1280, height: 720), visibleFrame: CGRect(x: 0, y: 70, width: 1280, height: 620)
    )
    static let highScreen = Screen(
        frame: CGRect(x: 0, y: 720, width: 1920, height: 1200), visibleFrame: CGRect(x: 0, y: 720, width: 1920, height: 1170)
    )
    /// The same two the other way round.
    static let lowScreenAbove = Screen(
        frame: CGRect(x: 0, y: 1200, width: 1280, height: 720), visibleFrame: CGRect(x: 0, y: 1200, width: 1280, height: 690)
    )
    static let highScreenBelow = Screen(
        frame: CGRect(x: 0, y: 0, width: 1920, height: 1200), visibleFrame: CGRect(x: 0, y: 70, width: 1920, height: 1100)
    )

    /// The system can list them in any order.
    static let pairsOfScreens = [
        [highScreen, lowScreen], [lowScreen, highScreen], [lowScreenAbove, highScreenBelow], [highScreenBelow, lowScreenAbove],
    ]

    /// What the window does when it is told to fit.
    private func fit(_ windowFrame: CGRect, on screens: [Screen]) -> CGRect {
        SettingsWindowPlacement(
            windowFrame: windowFrame, screen: SettingsWindowPlacement.screen(withTitleBarOfWindowAt: windowFrame, among: screens)
        ).frame(forFullHeight: Self.fullHeight)
    }

    @Test("across the border of a high and a low screen it finds its height at once and keeps it", arguments: SettingsWindowPlacementTests.pairsOfScreens)
    func border(screens: [Screen]) throws {
        let border = try #require(screens.map(\.frame.minY).max())
        for height in [300, 620, 690, Self.fullHeight] as [CGFloat] {
            // From where it only touches the border below to where it does above.
            for top in stride(from: border, through: border + height, by: 1) {
                let windowFrame = CGRect(x: 100, y: top - height, width: 540, height: height)
                let screen = try #require(SettingsWindowPlacement.screen(withTitleBarOfWindowAt: windowFrame, among: screens))
                let first = fit(windowFrame, on: screens)
                #expect(first.height == min(Self.fullHeight, screen.visibleFrame.height), "the top at \(top)")
                #expect(fit(first, on: screens) == first, "the top at \(top)")
            }
        }
    }

    @Test("the title bar tells which screen it is, however much of the window is on another one")
    func titleBar() {
        let screens = [Self.lowScreen, Self.highScreen]
        func screen(top: CGFloat, x: CGFloat = 100) -> Screen? {
            SettingsWindowPlacement.screen(
                withTitleBarOfWindowAt: CGRect(x: x, y: top - 600, width: 540, height: 600), among: screens
            )
        }
        #expect(screen(top: 721) == Self.highScreen)
        // Right below the border, the title bar is on the lower screen.
        #expect(screen(top: 720) == Self.lowScreen)
        // Only the middle counts, and beside both screens the closer one.
        #expect(screen(top: 700, x: 1000) == Self.lowScreen)
        #expect(screen(top: 700, x: 1011) == Self.lowScreen)
        #expect(screen(top: 700, x: 1031) == Self.highScreen)
        #expect(screen(top: 2000) == Self.highScreen)
        #expect(screen(top: 0) == Self.lowScreen)
    }

    @Test("it gets higher or lower at its bottom, and the title bar stays")
    func growing() {
        let windowFrame = CGRect(x: 100, y: 1400, width: 540, height: 400)
        #expect(fit(windowFrame, on: [Self.highScreen]) == CGRect(x: 100, y: 934, width: 540, height: 866))
        let highWindowFrame = CGRect(x: 100, y: 800, width: 540, height: 1000)
        #expect(fit(highWindowFrame, on: [Self.highScreen]) == CGRect(x: 100, y: 934, width: 540, height: 866))
    }

    @Test("without enough room below it moves up, but not off the screen", arguments: [
        SettingsWindowPlacementTests.lowScreen, SettingsWindowPlacementTests.highScreen,
        SettingsWindowPlacementTests.lowScreenAbove, SettingsWindowPlacementTests.highScreenBelow,
    ])
    func movingUp(screen: Screen) {
        for top in stride(from: screen.frame.minY + 1, through: screen.visibleFrame.maxY, by: 1) {
            let frame = fit(CGRect(x: 100, y: top - 300, width: 540, height: 300), on: [screen])
            #expect(frame.minY >= screen.visibleFrame.minY, "the top at \(top)")
            #expect(frame.maxY >= top && frame.maxY <= screen.visibleFrame.maxY, "the top at \(top)")
            #expect(frame.maxY == top || frame.minY == screen.visibleFrame.minY, "the top at \(top)")
        }
    }

    @Test("with the right height it stays where the user has put it, even partly off the screen")
    func rightHeight() {
        let windowFrame = CGRect(x: 100, y: 300, width: 540, height: Self.fullHeight)
        #expect(fit(windowFrame, on: [Self.highScreen]) == windowFrame)
        let lowWindowFrame = CGRect(x: 100, y: -400, width: 540, height: Self.lowScreen.visibleFrame.height)
        #expect(fit(lowWindowFrame, on: [Self.lowScreen]) == lowWindowFrame)
    }

    @Test("with its title bar beside all screens, the closest one counts, whatever the height of the window")
    func besideScreens() throws {
        // A narrow high screen above a wide low one, and a window dragged over the right edge of the upper one.
        let narrow = Screen(frame: CGRect(x: 0, y: 720, width: 1280, height: 1200), visibleFrame: CGRect(x: 0, y: 720, width: 1280, height: 1170))
        let wide = Screen(frame: CGRect(x: 0, y: 0, width: 1920, height: 720), visibleFrame: CGRect(x: 0, y: 70, width: 1920, height: 620))
        for screens in [[narrow, wide], [wide, narrow]] {
            for height in [Self.fullHeight, 620, 200] {
                let windowFrame = CGRect(x: 1080, y: 1260 - height, width: 540, height: height)
                #expect(SettingsWindowPlacement.screen(withTitleBarOfWindowAt: windowFrame, among: screens) == narrow)
            }
        }
        #expect(SettingsWindowPlacement.screen(withTitleBarOfWindowAt: CGRect(x: 0, y: 0, width: 540, height: 400), among: []) == nil)
    }

    @Test("without a screen nothing limits its height")
    func noScreen() {
        let placement = SettingsWindowPlacement(windowFrame: CGRect(x: 0, y: 0, width: 540, height: 400), screen: nil)
        #expect(placement.availableHeight == .greatestFiniteMagnitude)
        #expect(placement.frame(forFullHeight: 5000) == CGRect(x: 0, y: -4600, width: 540, height: 5000))
    }
}

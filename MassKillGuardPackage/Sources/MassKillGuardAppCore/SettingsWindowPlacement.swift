public import CoreGraphics

/// How high the settings window can be, and where it goes when its height changes.
///
/// All frames are the ones of AppKit, whose vertical axis points up.
public struct SettingsWindowPlacement: Equatable, Sendable {
    /// A screen, as far as it matters to a window.
    public struct Screen: Equatable, Sendable {
        public var frame: CGRect
        /// Without the menu bar and the Dock.
        public var visibleFrame: CGRect

        /// Creates a screen.
        public init(frame: CGRect, visibleFrame: CGRect) {
            self.frame = frame
            self.visibleFrame = visibleFrame
        }

        /// Whether the middle of the title bar of a window is on this screen.
        func hasTitleBar(ofWindowAt windowFrame: CGRect) -> Bool {
            // The title bar is below the upper edge of the window, so a window that
            // ends where this screen ends is on this one and not on the one above.
            frame.minX <= windowFrame.midX && windowFrame.midX < frame.maxX
                && frame.minY < windowFrame.maxY && windowFrame.maxY <= frame.maxY
        }

        /// How far the middle of the title bar of a window is from this screen, squared.
        func distance(toTitleBarOfWindowAt windowFrame: CGRect) -> CGFloat {
            let horizontal = max(frame.minX - windowFrame.midX, 0, windowFrame.midX - frame.maxX)
            let vertical = max(frame.minY - windowFrame.maxY, 0, windowFrame.maxY - frame.maxY)
            return horizontal * horizontal + vertical * vertical
        }
    }

    public var windowFrame: CGRect
    /// The screen that the window has to fit, or `nil` when nothing limits it.
    public var screen: Screen?

    /// Creates a placement on a screen that is known.
    public init(windowFrame: CGRect, screen: Screen?) {
        self.windowFrame = windowFrame
        self.screen = screen
    }

    /// Finds the screen with the title bar of a window, or the one closest to it when
    /// the user has dragged that beside all of them.
    ///
    /// The screen that has most of the window would be the wrong one: that changes
    /// with the height of the window. Between a high and a low screen, the window
    /// would get lower for one of them, and by that be on the other one, for which it
    /// would get higher again. The title bar stays where it is.
    ///
    /// - Returns: `nil` when there are no screens.
    public static func screen(withTitleBarOfWindowAt windowFrame: CGRect, among screens: some Collection<Screen>) -> Screen? {
        screens.first { $0.hasTitleBar(ofWindowAt: windowFrame) }
            ?? screens.min { $0.distance(toTitleBarOfWindowAt: windowFrame) < $1.distance(toTitleBarOfWindowAt: windowFrame) }
    }

    /// How high the window can be without going below the Dock or the menu bar.
    public var availableHeight: CGFloat {
        screen?.visibleFrame.height ?? .greatestFiniteMagnitude
    }

    /// Where the window goes when all that it shows needs a height, which it only gets
    /// as far as there is room.
    ///
    /// The title bar stays where it is, unless the window would leave the screen at
    /// the bottom. Then it moves up, and never further than its height allows. A
    /// window that has the right height already stays wherever the user has put it.
    public func frame(forFullHeight fullHeight: CGFloat) -> CGRect {
        let height = min(fullHeight, availableHeight)
        guard height != windowFrame.height else {
            return windowFrame
        }
        var frame = windowFrame
        frame.size.height = height
        frame.origin.y = max(windowFrame.maxY - height, screen?.visibleFrame.minY ?? -.greatestFiniteMagnitude)
        return frame
    }
}

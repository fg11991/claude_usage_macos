import AppKit

extension NSScreen {
    /// Height of the menu bar / notch band at the top of this screen.
    var topInset: CGFloat {
        // safeAreaInsets.top is the notch height on notched Macs; fall back to the
        // menu-bar gap (frame top minus visibleFrame top) otherwise.
        if safeAreaInsets.top > 0 { return safeAreaInsets.top }
        return max(0, frame.maxY - visibleFrame.maxY)
    }

    /// Width of the physical notch, if this screen has one.
    var notchWidth: CGFloat? {
        guard safeAreaInsets.top > 0 else { return nil }
        let left = auxiliaryTopLeftArea?.width ?? 0
        let right = auxiliaryTopRightArea?.width ?? 0
        guard left > 0, right > 0 else { return nil }
        return frame.width - left - right
    }

    /// The screen we want to render the notch UI on: the one with a real notch,
    /// else the main screen.
    static var notchScreen: NSScreen {
        screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? main ?? screens[0]
    }
}

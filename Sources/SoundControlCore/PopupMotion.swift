import Foundation

/// How the menu-bar popup moves when it opens and closes: it fades in while sliding down a few points from the
/// menu bar, and fades out in place, a little faster. With Reduce Motion on it only fades.
public struct PopupMotion: Equatable, Sendable {
    /// Points the popup starts above its final spot when it opens.
    public static let slideDistance: Double = 8
    /// Seconds the popup takes to open.
    public static let openDuration: Double = 0.18
    /// Seconds the popup takes to fade out when it closes.
    public static let closeDuration: Double = 0.1

    /// Added to the final frame's y to get the start frame (AppKit's y grows upward, so positive is higher).
    public let startOffsetY: Double
    public let startAlpha: Double
    public let duration: Double

    public static func opening(reduceMotion: Bool) -> PopupMotion {
        PopupMotion(startOffsetY: reduceMotion ? 0 : slideDistance, startAlpha: 0, duration: openDuration)
    }
}

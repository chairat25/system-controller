import Foundation

/// How bright the screen saver should be and how it gets there: dimming goes down in short steps that join into
/// one fade, while waking up crosses the whole range at once and needs a slower fade to stay easy on the eyes.
public struct ScreenLight: Equatable, Sendable {
    public enum Change: Sendable {
        case step, wake

        /// Seconds the screen takes to reach the new brightness. `step` matches the dimmer's poll interval; `wake`
        /// ends before the screen saver closes after a matching finger (1.8 s).
        public var duration: Double {
            switch self {
            case .step: 0.5
            case .wake: 1.2
            }
        }
    }

    public static let full = ScreenLight(brightness: 1)

    public let brightness: Double
    public let change: Change

    public init(brightness: Double, change: Change = .step) {
        self.brightness = brightness
        self.change = change
    }

    /// A preview follows the settings sliders closely, so it never uses the slow wake.
    public func moving(to next: Double, isPreviewing: Bool) -> ScreenLight {
        guard next != brightness else { return self }
        return ScreenLight(brightness: next, change: next > brightness && !isPreviewing ? .wake : .step)
    }
}

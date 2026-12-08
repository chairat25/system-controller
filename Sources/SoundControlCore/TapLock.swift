import Foundation

/// Locking the Mac by tapping the trackpad a set number of times. Off unless the user turns it on.
public struct TapLockSettings: Equatable, Sendable {
    public static let countRange: ClosedRange<Int> = 3...8
    public static let `default` = TapLockSettings(isEnabled: false, tapCount: 5)

    public let isEnabled: Bool
    public let tapCount: Int

    public init(isEnabled: Bool, tapCount: Int) {
        self.isEnabled = isEnabled
        self.tapCount = min(max(tapCount, Self.countRange.lowerBound), Self.countRange.upperBound)
    }

    public func withEnabled(_ value: Bool) -> Self { Self(isEnabled: value, tapCount: tapCount) }

    public func withTapCount(_ value: Int) -> Self { Self(isEnabled: isEnabled, tapCount: value) }
}

/// One finger resting on the trackpad in one frame. `x` and `y` run 0...1 from the bottom left corner.
public struct TouchSample: Equatable, Sendable {
    public let finger: Int
    public let x: Double
    public let y: Double
    /// How much of the finger touches; a graze along the edge is small.
    public let size: Double

    public init(finger: Int, x: Double, y: Double, size: Double) {
        self.finger = finger
        self.x = x
        self.y = y
        self.size = size
    }
}

/// A light tap: where the finger landed and when it left.
public struct TrackpadTap: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let time: Double

    public init(x: Double, y: Double, time: Double) {
        self.x = x
        self.y = y
        self.time = time
    }
}

/// What a finished contact turned out to be.
public enum ContactOutcome: Equatable, Sendable {
    case tap(TrackpadTap)
    /// A press-click, hold, swipe, graze or several fingers.
    case other
}

/// Turns trackpad frames into taps. A contact lasts from the first finger down until the last finger up.
public struct TapRecognizer: Sendable {
    static let maxDuration = 0.25
    static let maxTravel = 0.03
    static let minSize = 0.4

    private struct Contact: Sendable {
        let first: TouchSample
        let startTime: Double
        let startClickCount: UInt32
        /// The count at the last frame that still had a finger.
        let heldClickCount: UInt32
        let maxFingers: Int
        let maxTravel: Double
        let maxSize: Double
    }

    private let contact: Contact?

    public init() { contact = nil }

    private init(contact: Contact?) { self.contact = contact }

    /// `clickCount` is the system's running count of mouse-downs. It moving while a finger is down means a
    /// press-click; Tap to click posts its mouse-down only as the finger lifts, which does not count.
    public func processing(_ touches: [TouchSample], time: Double,
                           clickCount: UInt32) -> (next: TapRecognizer, outcome: ContactOutcome?) {
        guard let leading = touches.first else {
            guard let contact else { return (self, nil) }
            return (TapRecognizer(), Self.verdict(contact, time: time))
        }
        let current = contact ?? Contact(first: leading, startTime: time, startClickCount: clickCount,
                                         heldClickCount: clickCount, maxFingers: 0, maxTravel: 0, maxSize: 0)
        // Only the finger that started the contact can move it, so a second finger is not read as a swipe.
        let own = touches.first { $0.finger == current.first.finger }
        let travel = own.map { hypot($0.x - current.first.x, $0.y - current.first.y) } ?? 0
        let updated = Contact(first: current.first, startTime: current.startTime,
                              startClickCount: current.startClickCount, heldClickCount: clickCount,
                              maxFingers: max(current.maxFingers, touches.count),
                              maxTravel: max(current.maxTravel, travel),
                              maxSize: max(current.maxSize, own?.size ?? 0))
        return (TapRecognizer(contact: updated), nil)
    }

    private static func verdict(_ contact: Contact, time: Double) -> ContactOutcome {
        let isTap = contact.maxFingers == 1
            && time - contact.startTime <= maxDuration
            && contact.maxTravel <= maxTravel
            && contact.maxSize >= minSize
            && contact.heldClickCount == contact.startClickCount
        return isTap ? .tap(TrackpadTap(x: contact.first.x, y: contact.first.y, time: time)) : .other
    }
}

/// Counts taps that come quickly, one after another, at about the same spot.
public struct TapSequence: Sendable {
    static let maxGap = 0.5
    /// Distance from the first tap, as a share of the trackpad.
    static let maxSpread = 0.15

    private let first: TrackpadTap?
    private let last: TrackpadTap?
    private let count: Int

    public init() { self.init(first: nil, last: nil, count: 0) }

    private init(first: TrackpadTap?, last: TrackpadTap?, count: Int) {
        self.first = first
        self.last = last
        self.count = count
    }

    public func adding(_ tap: TrackpadTap, target: Int) -> (next: TapSequence, isComplete: Bool) {
        let continues: Bool
        if let first, let last {
            let gap = tap.time - last.time
            continues = gap >= 0 && gap <= Self.maxGap && hypot(tap.x - first.x, tap.y - first.y) <= Self.maxSpread
        } else {
            continues = false
        }
        let total = continues ? count + 1 : 1
        if total >= target { return (TapSequence(), true) }
        return (TapSequence(first: continues ? first : tap, last: tap, count: total), false)
    }
}

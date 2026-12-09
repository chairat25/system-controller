import Foundation

/// Locking the Mac by tapping the trackpad a set number of times. Off unless the user turns it on.
public struct TapLockSettings: Equatable, Sendable {
    public static let countRange: ClosedRange<Int> = 2...8
    public static let `default` = TapLockSettings(isEnabled: false, tapCount: 2)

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

/// A light tap: how many fingers made it, where their middle landed and when the last one left.
public struct TrackpadTap: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let time: Double
    public let fingers: Int

    public init(x: Double, y: Double, time: Double, fingers: Int = 1) {
        self.x = x
        self.y = y
        self.time = time
        self.fingers = fingers
    }
}

/// What a finished contact turned out to be.
public enum ContactOutcome: Equatable, Sendable {
    case tap(TrackpadTap)
    /// A press-click, hold, swipe, graze or a number of fingers that no tap uses.
    case other
}

/// Turns trackpad frames into taps. A contact lasts from the first finger down until the last finger up.
public struct TapRecognizer: Sendable {
    static let maxDuration = 0.25
    /// Several fingers never land or lift quite together.
    static let maxMultiFingerDuration = 0.35
    static let maxTravel = 0.03
    static let minSize = 0.4

    private struct Contact: Sendable {
        /// Where each finger landed, by its identifier.
        let landings: [Int: TouchSample]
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
        guard !touches.isEmpty else {
            guard let contact else { return (self, nil) }
            return (TapRecognizer(), Self.verdict(contact, time: time))
        }
        let landings = touches.reduce(into: contact?.landings ?? [:]) { found, touch in
            if found[touch.finger] == nil { found[touch.finger] = touch }
        }
        // Each finger is measured from its own landing, so another one arriving is not read as a swipe.
        let travel = touches.compactMap { touch in
            landings[touch.finger].map { hypot(touch.x - $0.x, touch.y - $0.y) }
        }.max() ?? 0
        let updated = Contact(landings: landings, startTime: contact?.startTime ?? time,
                              startClickCount: contact?.startClickCount ?? clickCount, heldClickCount: clickCount,
                              maxFingers: max(contact?.maxFingers ?? 0, touches.count),
                              maxTravel: max(contact?.maxTravel ?? 0, travel),
                              maxSize: max(contact?.maxSize ?? 0, touches.map(\.size).max() ?? 0))
        return (TapRecognizer(contact: updated), nil)
    }

    private static func verdict(_ contact: Contact, time: Double) -> ContactOutcome {
        let longest = contact.maxFingers == 1 ? maxDuration : maxMultiFingerDuration
        let isTap = [BreakStages.stepFingers, BreakStages.startFingers].contains(contact.maxFingers)
            && time - contact.startTime <= longest
            && contact.maxTravel <= maxTravel
            && contact.maxSize >= minSize
            && contact.heldClickCount == contact.startClickCount
        guard isTap else { return .other }
        let count = Double(contact.landings.count)
        return .tap(TrackpadTap(x: contact.landings.values.reduce(0) { $0 + $1.x } / count,
                                y: contact.landings.values.reduce(0) { $0 + $1.y } / count,
                                time: time, fingers: contact.maxFingers))
    }
}

/// Counts taps that come quickly, one after another, at about the same spot.
public struct TapSequence: Sendable {
    /// From one lift to the next, so it holds the next tap's own contact too; three fingers are not quick.
    static let maxGap = 0.7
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

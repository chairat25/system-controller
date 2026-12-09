/// How far the taps have taken the break. A quick run of three-finger taps cracks the glass (step 0), which no
/// ordinary click does by accident. Then every one-finger tap opens it one step more: two steps of a growing hole,
/// three of further breaking, the last of which clears the screen. A pause longer than `healDelay` lets the glass
/// heal, and the count starts over.
public struct BreakStages: Sendable {
    public static let healDelay = 3.0
    public static let finalStep = 5
    public static let startFingers = 3
    public static let stepFingers = 1

    private let sequence: TapSequence
    /// The step the glass is at, nil while it is whole.
    private let step: Int?
    private let lastTapTime: Double

    public init() { self.init(sequence: TapSequence(), step: nil, lastTapTime: 0) }

    private init(sequence: TapSequence, step: Int?, lastTapTime: Double) {
        self.sequence = sequence
        self.step = step
        self.lastTapTime = lastTapTime
    }

    /// `step` in the result is the one this tap reaches, nil when it only counts towards the first.
    public func adding(_ tap: TrackpadTap, target: Int) -> (next: BreakStages, step: Int?) {
        if let step, (0...Self.healDelay).contains(tap.time - lastTapTime) {
            // Another three-finger tap on a broken screen changes nothing.
            guard tap.fingers == Self.stepFingers else { return (self, nil) }
            let reached = step + 1
            let next = reached >= Self.finalStep
                ? BreakStages()
                : BreakStages(sequence: TapSequence(), step: reached, lastTapTime: tap.time)
            return (next, reached)
        }
        guard tap.fingers == Self.startFingers else { return (BreakStages(), nil) }
        let counted = (step == nil ? sequence : TapSequence()).adding(tap, target: target)
        let broke: Int? = counted.isComplete ? 0 : nil
        return (BreakStages(sequence: counted.next, step: broke, lastTapTime: tap.time), broke)
    }

    /// A press-click, hold or swipe: ends a run of taps, but leaves a break as it is.
    public func interrupted() -> BreakStages {
        step == nil ? BreakStages() : self
    }
}

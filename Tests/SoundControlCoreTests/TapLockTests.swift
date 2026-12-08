import Foundation
import Testing
@testable import SoundControlCore

@Suite("Tap lock settings")
struct TapLockSettingsTests {
    @Test("is off by default and asks for five taps")
    func defaults() {
        #expect(!TapLockSettings.default.isEnabled)
        #expect(TapLockSettings.default.tapCount == 5)
    }

    @Test("keeps the tap count inside the allowed range")
    func clamps() {
        #expect(TapLockSettings(isEnabled: true, tapCount: 1).tapCount == 3)
        #expect(TapLockSettings(isEnabled: true, tapCount: 99).tapCount == 8)
    }

    @Test("round-trips in app settings and survives other changes; old files stay off")
    func persists() throws {
        let set = AppSettings.default.withTapLock(TapLockSettings(isEnabled: true, tapCount: 7))
        let changed = set.withLanguage(.thai).withAutoUpdate(true).withPopupShortcut(nil)
            .withThrowFrameRate(.default).withMascotStyle(.default).withResourceSaving(.default)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(changed))
        #expect(decoded.tapLock == TapLockSettings(isEnabled: true, tapCount: 7))
        let old = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(old.tapLock == .default)
    }
}

@Suite("Tap recognizer")
struct TapRecognizerTests {
    private func finger(_ id: Int = 1, x: Double = 0.5, y: Double = 0.5, size: Double = 0.7) -> TouchSample {
        TouchSample(finger: id, x: x, y: y, size: size)
    }

    /// Feeds frames in order and returns what the last one produced.
    private func outcome(of frames: [(touches: [TouchSample], time: Double, clicks: UInt32)]) -> ContactOutcome? {
        var recognizer = TapRecognizer()
        var last: ContactOutcome?
        for frame in frames {
            let step = recognizer.processing(frame.touches, time: frame.time, clickCount: frame.clicks)
            recognizer = step.next
            last = step.outcome
        }
        return last
    }

    @Test("a short, still, single finger is a tap at the place it landed")
    func tap() {
        let result = outcome(of: [([finger(x: 0.2, y: 0.9)], 10.00, 4), ([finger(x: 0.21, y: 0.9)], 10.05, 4),
                                  ([], 10.08, 4)])
        #expect(result == .tap(TrackpadTap(x: 0.2, y: 0.9, time: 10.08)))
    }

    @Test("nothing is reported while the finger is still down, or with no finger at all")
    func ongoing() {
        #expect(outcome(of: [([finger()], 1, 0)]) == nil)
        #expect(outcome(of: [([], 1, 0)]) == nil)
    }

    @Test("holding too long is not a tap")
    func held() {
        #expect(outcome(of: [([finger()], 1, 0), ([], 1.4, 0)]) == .other)
    }

    @Test("moving is not a tap")
    func moved() {
        #expect(outcome(of: [([finger(x: 0.5)], 1, 0), ([finger(x: 0.6)], 1.05, 0), ([], 1.08, 0)]) == .other)
    }

    @Test("two fingers are not a tap, even if one lifts first")
    func twoFingers() {
        let result = outcome(of: [([finger(1)], 1, 0), ([finger(1), finger(2, x: 0.7)], 1.02, 0),
                                  ([finger(2, x: 0.7)], 1.05, 0), ([], 1.07, 0)])
        #expect(result == .other)
    }

    @Test("a grazing touch is too small to count")
    func graze() {
        #expect(outcome(of: [([finger(size: 0.2)], 1, 0), ([], 1.05, 0)]) == .other)
    }

    @Test("with Tap to click, the mouse-down that arrives with the lift is the tap's own")
    func tapToClick() {
        let result = outcome(of: [([finger()], 1, 3), ([], 1.05, 4)])
        #expect(result == .tap(TrackpadTap(x: 0.5, y: 0.5, time: 1.05)))
    }

    @Test("a press that clicked while the finger was down is not a tap")
    func clicked() {
        #expect(outcome(of: [([finger()], 1, 3), ([finger()], 1.1, 4), ([], 1.15, 4)]) == .other)
    }
}

@Suite("Tap sequence")
struct TapSequenceTests {
    private func run(_ taps: [TrackpadTap], target: Int) -> [Bool] {
        var sequence = TapSequence()
        return taps.map { tap in
            let step = sequence.adding(tap, target: target)
            sequence = step.next
            return step.isComplete
        }
    }

    private func tap(_ time: Double, x: Double = 0.5, y: Double = 0.5) -> TrackpadTap {
        TrackpadTap(x: x, y: y, time: time)
    }

    @Test("completes on the tap that reaches the target, then starts over")
    func completes() {
        #expect(run([tap(0), tap(0.3), tap(0.6), tap(0.9)], target: 3) == [false, false, true, false])
    }

    @Test("a long pause starts the count again")
    func pause() {
        #expect(run([tap(0), tap(0.3), tap(1.5), tap(1.8), tap(2.1)], target: 3)
                == [false, false, false, false, true])
    }

    @Test("a tap far from the first one starts the count again")
    func farAway() {
        #expect(run([tap(0), tap(0.3), tap(0.6, x: 0.9), tap(0.9, x: 0.9), tap(1.2, x: 0.9)], target: 3)
                == [false, false, false, false, true])
    }

    @Test("time running backwards starts the count again")
    func clockReset() {
        #expect(run([tap(100), tap(100.2), tap(5), tap(5.2)], target: 3) == [false, false, false, false])
    }
}

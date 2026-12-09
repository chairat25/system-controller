import Testing
@testable import SoundControlCore

@Suite("Break stages")
struct BreakStagesTests {
    private func tap(_ time: Double, fingers: Int, x: Double = 0.5, y: Double = 0.5) -> TrackpadTap {
        TrackpadTap(x: x, y: y, time: time, fingers: fingers)
    }

    /// Feeds taps to a fresh counter and returns the step each one caused.
    private func steps(_ taps: [(time: Double, fingers: Int)], target: Int = 2) -> [Int?] {
        taps.reduce(into: (stages: BreakStages(), steps: [Int?]())) { state, next in
            let result = state.stages.adding(tap(next.time, fingers: next.fingers), target: target)
            state.stages = result.next
            state.steps.append(result.step)
        }.steps
    }

    /// Two quick three-finger taps: the glass has just cracked at 0.2 s.
    private var broken: BreakStages {
        BreakStages().adding(tap(0, fingers: 3), target: 2).next.adding(tap(0.2, fingers: 3), target: 2).next
    }

    @Test("three-finger taps crack the glass, then every one-finger tap goes one step further")
    func runsThroughEveryStep() {
        let result = steps([(0, 3), (0.3, 3), (1.3, 1), (2.3, 1), (3.3, 1), (4.3, 1), (5.3, 1)])
        #expect(result == [nil, 0, 1, 2, 3, 4, 5])
        #expect(BreakStages.finalStep == 5)
    }

    @Test("one-finger taps never crack whole glass")
    func ordinaryTapsDoNotStart() {
        #expect(steps([(0, 1), (0.2, 1), (0.4, 1), (0.6, 1)]) == [nil, nil, nil, nil])
    }

    @Test("a one-finger tap during the count starts it over")
    func ordinaryTapEndsTheCount() {
        #expect(steps([(0, 3), (0.2, 1), (0.4, 3), (0.6, 3)]) == [nil, nil, nil, 0])
    }

    @Test("another three-finger tap after the crack changes nothing")
    func triggerTapAfterTheCrack() {
        let again = broken.adding(tap(0.5, fingers: 3), target: 2)
        #expect(again.step == nil)
        #expect(again.next.adding(tap(1, fingers: 1), target: 2).step == 1)
    }

    @Test("further taps may be anywhere on the trackpad")
    func followUpTapsAnywhere() {
        #expect(broken.adding(tap(1, fingers: 1, x: 0.9, y: 0.9), target: 2).step == 1)
    }

    @Test("a pause longer than the healing delay starts over")
    func healsAfterAPause() {
        let late = 0.2 + BreakStages.healDelay + 0.1
        #expect(steps([(0, 3), (0.2, 3), (late, 1), (late + 0.2, 3), (late + 0.4, 3)]) == [nil, 0, nil, nil, 0])
    }

    @Test("after the last step the next taps start over")
    func startsOverAfterTheLastStep() {
        let result = steps([(0, 3), (0.2, 3), (0.4, 1), (0.6, 1), (0.8, 1), (1.0, 1), (1.2, 1),
                            (1.4, 3), (1.6, 3)])
        #expect(Array(result.suffix(2)) == [nil, 0])
    }

    @Test("a click or swipe ends a run of taps but leaves a break as it is")
    func interruptions() {
        let counting = BreakStages().adding(tap(0, fingers: 3), target: 2).next.interrupted()
        #expect(counting.adding(tap(0.2, fingers: 3), target: 2).step == nil)
        #expect(broken.interrupted().adding(tap(0.4, fingers: 1), target: 2).step == 1)
    }
}

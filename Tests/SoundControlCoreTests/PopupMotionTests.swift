import Testing
@testable import SoundControlCore

@Suite("Popup motion")
struct PopupMotionTests {
    @Test("opening starts above the final spot so the popup slides down into place")
    func openingStartsAboveFinalSpot() {
        let motion = PopupMotion.opening(reduceMotion: false)

        #expect(motion.startOffsetY == PopupMotion.slideDistance)
        #expect(motion.startOffsetY > 0)
        #expect(motion.startAlpha == 0)
        #expect(motion.duration == PopupMotion.openDuration)
    }

    @Test("opening with Reduce Motion fades in place without sliding")
    func openingWithReduceMotionDoesNotSlide() {
        let motion = PopupMotion.opening(reduceMotion: true)

        #expect(motion.startOffsetY == 0)
        #expect(motion.startAlpha == 0)
        #expect(motion.duration == PopupMotion.openDuration)
    }

    @Test("closing is a fade that is shorter than opening")
    func closingIsShorterFade() {
        #expect(PopupMotion.closeDuration > 0)
        #expect(PopupMotion.closeDuration < PopupMotion.openDuration)
    }

    @Test("open stays quick enough not to feel slow")
    func openStaysQuick() {
        #expect(PopupMotion.openDuration <= 0.2)
    }
}

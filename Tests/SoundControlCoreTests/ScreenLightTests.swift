import Testing
@testable import SoundControlCore

@Suite("Screen light")
struct ScreenLightTests {
    @Test("getting brighter is a slow wake")
    func wakes() {
        let light = ScreenLight(brightness: 0.1).moving(to: 1, isPreviewing: false)
        #expect(light == ScreenLight(brightness: 1, change: .wake))
        #expect(light.change.duration > ScreenLight.Change.step.duration)
    }

    @Test("getting darker follows the dimming steps")
    func dims() {
        #expect(ScreenLight.full.moving(to: 0.9, isPreviewing: false) == ScreenLight(brightness: 0.9, change: .step))
    }

    @Test("a preview follows the slider without the slow wake")
    func previews() {
        #expect(ScreenLight(brightness: 0.1).moving(to: 0.3, isPreviewing: true).change == .step)
    }

    @Test("the same brightness keeps the running change")
    func unchanged() {
        let waking = ScreenLight(brightness: 1, change: .wake)
        #expect(waking.moving(to: 1, isPreviewing: false) == waking)
    }
}

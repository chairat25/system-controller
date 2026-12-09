import Foundation
import os
import Testing
@testable import SoundControlCore

@Suite("Touch frame relay")
struct TouchFrameRelayTests {
    @Test("handing the handler out over and over never deepens the call")
    func staysShallow() {
        let depth = OSAllocatedUnfairLock(initialState: 0)
        let relay = TouchFrameRelay()
        relay.set { _, _, _ in depth.withLock { $0 = Thread.callStackReturnAddresses.count } }
        relay.current?(1, [], 0)
        let first = depth.withLock { $0 }
        for _ in 0..<500 { _ = relay.current }
        relay.current?(1, [], 0)
        #expect(depth.withLock { $0 } == first)
    }

    @Test("passes frames to the handler that is set, and to none once cleared")
    func setsAndClears() {
        let seen = OSAllocatedUnfairLock(initialState: [UInt]())
        let relay = TouchFrameRelay()
        #expect(relay.current == nil)
        relay.set { device, _, _ in seen.withLock { $0.append(device) } }
        relay.current?(3, [], 0)
        relay.set(nil)
        #expect(relay.current == nil)
        #expect(seen.withLock { $0 } == [3])
    }
}

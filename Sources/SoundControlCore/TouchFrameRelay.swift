import os

public typealias TouchFrameHandler = @Sendable (_ device: UInt, _ touches: [TouchSample], _ time: Double) -> Void

/// Holds the one handler that the trackpad's thread asks for on every frame.
///
/// The closure is kept inside a struct on purpose. A bare closure as the state of a generic lock is wrapped in
/// another thunk each time it is read and written back, so every frame made the next call one level deeper until
/// the trackpad thread ran out of stack and the app crashed.
public struct TouchFrameRelay: Sendable {
    private struct Box: Sendable {
        let handle: TouchFrameHandler
    }

    private let box = OSAllocatedUnfairLock<Box?>(initialState: nil)

    public init() {}

    public func set(_ next: TouchFrameHandler?) {
        let replacement = next.map { Box(handle: $0) }
        box.withLock { $0 = replacement }
    }

    public var current: TouchFrameHandler? { box.withLock { $0 }?.handle }
}

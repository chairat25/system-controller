import Darwin
import Foundation
import os
import SoundControlCore

/// Reads raw finger positions from the trackpads through Apple's private MultitouchSupport framework.
/// No public API reports touches outside the app's own windows. The framework is loaded at run time, so
/// if a macOS update changes it away, `start` returns false and the rest of the app is unaffected.
///
/// Used from the main thread only; frames arrive on the framework's own thread.
final class TrackpadTouchReader {
    typealias FrameHandler = @Sendable (_ device: UInt, _ touches: [TouchSample], _ time: Double) -> Void

    private typealias Device = UnsafeMutableRawPointer
    private typealias ContactCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                                                        Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Register = @convention(c) (UnsafeMutableRawPointer, ContactCallback) -> Void
    private typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Int32
    private typealias SurfaceSize = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>,
                                                    UnsafeMutablePointer<Int32>) -> Int32

    private struct Functions {
        let createList: CreateList
        let register: Register
        let unregister: Register
        let start: Start
        let stop: Stop
        let surfaceSize: SurfaceSize?
    }

    /// Layout of the framework's touch record, in bytes.
    private enum Record {
        static let stride = 96
        static let identifier = 16
        static let state = 20
        static let x = 32
        static let y = 36
        static let size = 48
        /// "Making contact", "touching" and "breaking contact"; other states are hovering.
        static let touching: ClosedRange<Int32> = 3...5
        static let maxFingers = 20
    }

    private static let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
    /// The C callback carries no context pointer, so the one handler lives here.
    private static let handler = OSAllocatedUnfairLock<FrameHandler?>(initialState: nil)

    private static let callback: ContactCallback = { device, records, count, time, _ in
        guard let device, let handler = TrackpadTouchReader.handler.withLock({ $0 }) else { return 0 }
        handler(UInt(bitPattern: device), TrackpadTouchReader.touches(records, count: Int(count)), time)
        return 0
    }

    private var devices: [Device] = []
    /// Owns the device objects while they are running.
    private var deviceList: CFArray?
    private lazy var functions: Functions? = Self.load()

    var isRunning: Bool { !devices.isEmpty }

    /// False when there is no framework or no trackpad to read.
    func start(_ onFrame: @escaping FrameHandler) -> Bool {
        stop()
        guard let functions, let list = functions.createList()?.takeRetainedValue() else { return false }
        let found = (0..<CFArrayGetCount(list)).compactMap { index in
            CFArrayGetValueAtIndex(list, index).map { Device(mutating: $0) }
        }.filter { Self.isTrackpad($0, functions) }
        guard !found.isEmpty else { return false }
        Self.handler.withLock { $0 = onFrame }
        for device in found {
            functions.register(device, Self.callback)
            _ = functions.start(device, 0)
        }
        deviceList = list
        devices = found
        return true
    }

    func stop() {
        // Nothing running also means the framework need not be loaded at all.
        guard isRunning else { return }
        Self.handler.withLock { $0 = nil }
        if let functions {
            for device in devices {
                functions.unregister(device, Self.callback)
                _ = functions.stop(device)
            }
        }
        devices = []
        deviceList = nil
    }

    /// A Magic Mouse is a touch surface too, but taller than it is wide, and a Touch Bar is a very long strip.
    private static func isTrackpad(_ device: Device, _ functions: Functions) -> Bool {
        guard let surfaceSize = functions.surfaceSize else { return true }
        var width: Int32 = 0
        var height: Int32 = 0
        guard surfaceSize(device, &width, &height) == 0 else { return true }
        return width >= height && width < height * 3
    }

    private static func touches(_ records: UnsafeMutableRawPointer?, count: Int) -> [TouchSample] {
        guard let records, count > 0, count <= Record.maxFingers else { return [] }
        return (0..<count).compactMap { index in
            let record = records + index * Record.stride
            let state = record.load(fromByteOffset: Record.state, as: Int32.self)
            guard Record.touching.contains(state) else { return nil }
            return TouchSample(finger: Int(record.load(fromByteOffset: Record.identifier, as: Int32.self)),
                               x: Double(record.load(fromByteOffset: Record.x, as: Float.self)),
                               y: Double(record.load(fromByteOffset: Record.y, as: Float.self)),
                               size: Double(record.load(fromByteOffset: Record.size, as: Float.self)))
        }
    }

    private static func load() -> Functions? {
        guard let library = dlopen(path, RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard let createList = symbol("MTDeviceCreateList", as: CreateList.self),
              let register = symbol("MTRegisterContactFrameCallback", as: Register.self),
              let unregister = symbol("MTUnregisterContactFrameCallback", as: Register.self),
              let start = symbol("MTDeviceStart", as: Start.self),
              let stop = symbol("MTDeviceStop", as: Stop.self)
        else { return nil }
        return Functions(createList: createList, register: register, unregister: unregister, start: start,
                         stop: stop, surfaceSize: symbol("MTDeviceGetSensorSurfaceDimensions", as: SurfaceSize.self))
    }
}

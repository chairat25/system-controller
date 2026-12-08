import AppKit
import CoreGraphics
import Observation
import OSLog
import SoundControlCore

/// Locks the Mac when the trackpad is tapped the set number of times: the glass cracks from the tapped spot,
/// then the owner lock takes over. The trackpad is read only while the feature is on.
@MainActor
@Observable
final class TapLockController {
    /// Set when the feature is on but this Mac gives no trackpad to read.
    private(set) var problem: String?

    /// A Bluetooth trackpad reconnects a while after the Mac wakes, so look again a few times.
    private static let wakeRetryDelays: [TimeInterval] = [0, 5, 15]

    @ObservationIgnored private let reader = TrackpadTouchReader()
    @ObservationIgnored private let counter = TapCounter()
    @ObservationIgnored private var settings = TapLockSettings.default
    @ObservationIgnored private var overlay: CrackOverlay?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var isLocked: @MainActor () -> Bool = { false }
    @ObservationIgnored private var lock: @MainActor () -> Void = {}
    @ObservationIgnored private let logger = Logger(subsystem: "com.pond.soundcontrol", category: "TapLock")

    func start(settings: TapLockSettings,
               isLocked: @escaping @MainActor () -> Bool,
               lock: @escaping @MainActor () -> Void) {
        self.isLocked = isLocked
        self.lock = lock
        // The framework stops delivering frames across sleep, so read the devices afresh on wake.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartAfterWake() }
        }
        apply(settings)
    }

    func apply(_ next: TapLockSettings) {
        settings = next
        counter.setTarget(next.tapCount)
        // Turning it off also restarts, which clears a warning left by a failed start.
        if !next.isEnabled || !reader.isRunning { restart() }
    }

    /// Plays the cracks on the screen under the pointer, then closes them again without locking.
    func preview(x: Double, y: Double) {
        guard overlay == nil, let screen = Self.pointerScreen() else { return }
        crack(on: screen, x: x, y: y) {}
    }

    private func restartAfterWake() {
        for delay in Self.wakeRetryDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.restart() }
            }
        }
    }

    private func restart() {
        reader.stop()
        guard settings.isEnabled else {
            report(nil)
            return
        }
        let counter = counter
        let isReading = reader.start { [weak self] device, touches, time in
            guard let tap = counter.process(device: device, touches: touches, time: time) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.trigger(at: tap) }
            }
        }
        if !isReading { logger.error("No trackpad to read for tap to lock") }
        report(isReading ? nil : "No trackpad could be read on this Mac.")
    }

    private func report(_ next: String?) {
        if next != problem { problem = next }
    }

    private func trigger(at tap: TrackpadTap) {
        guard settings.isEnabled, overlay == nil, !isLocked(), Self.isSessionActive else { return }
        // Without these the lock cannot start; let it explain why instead of cracking the screen for nothing.
        guard OwnerAuth.isAvailable, KeyboardBlocker.hasPermission, let screen = Self.pointerScreen() else {
            lock()
            return
        }
        crack(on: screen, x: tap.x, y: tap.y) { [weak self] in self?.lock() }
    }

    private func crack(on screen: NSScreen, x: Double, y: Double, then finish: @escaping @MainActor () -> Void) {
        let next = CrackOverlay(screen: screen, x: x, y: y)
        overlay = next
        DispatchQueue.main.asyncAfter(deadline: .now() + CrackOverlay.totalDuration) { [weak self] in
            MainActor.assumeIsolated {
                finish()
                next.close()
                self?.overlay = nil
            }
        }
    }

    private static func pointerScreen() -> NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
    }

    /// False on the macOS lock screen and while another user has the Mac.
    private static var isSessionActive: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        let isScreenLocked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
        let isOnConsole = session[kCGSessionOnConsoleKey as String] as? Bool ?? true
        return !isScreenLocked && isOnConsole
    }
}

/// Counts taps on the thread the trackpad reports on, so only a finished run of taps reaches the main thread.
private final class TapCounter: @unchecked Sendable {
    private let guardLock = NSLock()
    private var recognizers: [UInt: TapRecognizer] = [:]
    private var sequence = TapSequence()
    private var target = TapLockSettings.default.tapCount

    func setTarget(_ value: Int) {
        guardLock.withLock {
            target = value
            sequence = TapSequence()
        }
    }

    /// The tap that completes the run, or nil.
    func process(device: UInt, touches: [TouchSample], time: Double) -> TrackpadTap? {
        guardLock.withLock {
            let step = (recognizers[device] ?? TapRecognizer())
                .processing(touches, time: time, clickCount: Self.clickCount)
            recognizers[device] = step.next
            switch step.outcome {
            case .tap(let tap):
                let counted = sequence.adding(tap, target: target)
                sequence = counted.next
                return counted.isComplete ? tap : nil
            case .other:
                sequence = TapSequence()
                return nil
            case nil:
                return nil
            }
        }
    }

    private static var clickCount: UInt32 {
        CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown)
            &+ CGEventSource.counterForEventType(.hidSystemState, eventType: .rightMouseDown)
    }
}

import AppKit
import CoreGraphics
import Observation
import OSLog
import SoundControlCore

/// Locks the Mac by tapping the trackpad: the set number of three-finger taps cracks the glass at the pointer,
/// one-finger taps break it open onto the screen saver, and when none of it is left the owner lock takes over.
/// Stopping lets the glass heal. The trackpad is read only while the feature is on.
@MainActor
@Observable
final class TapLockController {
    /// Set when the feature is on but this Mac gives no trackpad to read.
    private(set) var problem: String?

    /// A Bluetooth trackpad reconnects a while after the Mac wakes, so look again a few times.
    private static let wakeRetryDelays: [TimeInterval] = [0, 5, 15]
    /// Time for a tap made just before the healing delay ran out to arrive from the trackpad's thread.
    private static let healGrace: TimeInterval = 0.15
    private static let previewStepInterval: TimeInterval = 0.8

    @ObservationIgnored private let reader = TrackpadTouchReader()
    @ObservationIgnored private let counter = TapCounter()
    @ObservationIgnored private var settings = TapLockSettings.default
    @ObservationIgnored private var overlay: CrackOverlay?
    @ObservationIgnored private var pendingHeal: DispatchWorkItem?
    /// Set once the last of the glass is falling, when the lock is already on its way.
    @ObservationIgnored private var isFinishing = false
    /// A preview runs on its own timers, so real taps leave it alone.
    @ObservationIgnored private var isPreviewing = false
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var isLocked: @MainActor () -> Bool = { false }
    @ObservationIgnored private var lock: @MainActor (ScreenSaverEntrance?) -> Void = { _ in }
    @ObservationIgnored private var screenSaver: @MainActor () -> ScreenSaverSettings = { .default }
    @ObservationIgnored private let logger = Logger(subsystem: "com.pond.soundcontrol", category: "TapLock")

    func start(settings: TapLockSettings,
               isLocked: @escaping @MainActor () -> Bool,
               screenSaver: @escaping @MainActor () -> ScreenSaverSettings,
               lock: @escaping @MainActor (ScreenSaverEntrance?) -> Void) {
        self.isLocked = isLocked
        self.screenSaver = screenSaver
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
        if !next.isEnabled { discard() }
    }

    /// Plays every step from the pointer, then lets the glass heal without locking.
    func preview() {
        guard overlay == nil, let next = makeOverlay() else { return }
        overlay = next
        isPreviewing = true
        for step in 1...(BreakStages.finalStep + 1) {
            let delay = CrackScene.spreadDuration + Self.previewStepInterval * Double(step - 1)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.overlay === next else { return }
                    if step <= BreakStages.finalStep {
                        next.advance(to: step)
                    } else {
                        self.heal()
                    }
                }
            }
        }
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
            guard let step = counter.process(device: device, touches: touches, time: time) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.reach(step) }
            }
        }
        if !isReading { logger.error("No trackpad to read for tap to lock") }
        report(isReading ? nil : "No trackpad could be read on this Mac.")
    }

    private func report(_ next: String?) {
        if next != problem { problem = next }
    }

    private func reach(_ step: Int) {
        guard settings.isEnabled, !isLocked(), Self.isSessionActive else {
            discard()
            return
        }
        guard !isPreviewing else {
            counter.reset()
            return
        }
        guard step > 0 else {
            begin()
            return
        }
        // A step without cracks on screen belongs to a break that never started or has healed.
        guard let overlay, !isFinishing else {
            counter.reset()
            return
        }
        overlay.advance(to: step)
        if step >= BreakStages.finalStep {
            finish(overlay)
        } else {
            scheduleHeal()
        }
    }

    private func begin() {
        guard overlay == nil else { return }
        // Without these the lock cannot start; let it explain why instead of cracking the screen for nothing.
        guard OwnerAuth.isAvailable, KeyboardBlocker.hasPermission else {
            counter.reset()
            lock(nil)
            return
        }
        overlay = makeOverlay()
        scheduleHeal()
    }

    /// Breaks the screen the pointer is on, right where it rests.
    private func makeOverlay() -> CrackOverlay? {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else {
            return nil
        }
        return CrackOverlay(screen: screen, origin: CrackPattern.origin(pointer: pointer, in: screen.frame),
                            saver: screenSaver())
    }

    /// Locks once the last of the glass has fallen.
    private func finish(_ broken: CrackOverlay) {
        isFinishing = true
        pendingHeal?.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + CrackScene.lockDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.overlay === broken else { return }
                if !self.isLocked() { self.lock(broken.entrance) }
                self.discard()
            }
        }
    }

    private func scheduleHeal() {
        pendingHeal?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.heal() }
        }
        pendingHeal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + BreakStages.healDelay + Self.healGrace, execute: work)
    }

    private func heal() {
        guard !isFinishing else { return }
        overlay?.heal()
        overlay = nil
        isPreviewing = false
        counter.reset()
    }

    /// Takes the cracks away at once.
    private func discard() {
        pendingHeal?.cancel()
        pendingHeal = nil
        overlay?.close()
        overlay = nil
        isFinishing = false
        isPreviewing = false
        counter.reset()
    }

    /// False on the macOS lock screen and while another user has the Mac.
    private static var isSessionActive: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        let isScreenLocked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
        let isOnConsole = session[kCGSessionOnConsoleKey as String] as? Bool ?? true
        return !isScreenLocked && isOnConsole
    }
}

/// Counts taps on the thread the trackpad reports on, so only taps that change the glass reach the main thread.
private final class TapCounter: @unchecked Sendable {
    private let guardLock = NSLock()
    private var recognizers: [UInt: TapRecognizer] = [:]
    private var stages = BreakStages()
    private var target = TapLockSettings.default.tapCount

    func setTarget(_ value: Int) {
        guardLock.withLock {
            target = value
            stages = BreakStages()
        }
    }

    func reset() {
        guardLock.withLock { stages = BreakStages() }
    }

    /// The step of the break this frame reaches, nil when it reaches none.
    func process(device: UInt, touches: [TouchSample], time: Double) -> Int? {
        guardLock.withLock {
            let step = (recognizers[device] ?? TapRecognizer())
                .processing(touches, time: time, clickCount: Self.clickCount)
            recognizers[device] = step.next
            switch step.outcome {
            case .tap(let tap):
                let counted = stages.adding(tap, target: target)
                stages = counted.next
                return counted.step
            case .other:
                stages = stages.interrupted()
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

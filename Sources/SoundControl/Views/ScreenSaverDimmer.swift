import AppKit
import Observation
import SoundControlCore

/// Tracks how long the screen saver has been left alone and publishes the brightness for that idle time.
/// The mouse, the trackpad and a finger on Touch ID count as activity and fade the light back in.
/// One dimmer drives every screen.
/// While a settings drawer is open it can show the fully dimmed look instead, so changes are seen as they are made.
@MainActor
@Observable
final class ScreenSaverDimmer {
    private static let pollInterval: TimeInterval = ScreenLight.Change.step.duration
    private static let wakingEvents: NSEvent.EventTypeMask = [
        .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel
    ]

    private(set) var light = ScreenLight.full
    /// The owner's choice in the drawers: show the dimmed look while a drawer is open.
    /// Off by default: a fully dark level would hide every change made in the drawer.
    var isPreviewWanted = false {
        didSet { tick() }
    }

    @ObservationIgnored private let settings: @MainActor () -> ScreenSaverSettings
    @ObservationIgnored private var openDrawers = 0
    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var lastMouse = NSEvent.mouseLocation
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var eventMonitor: Any?

    init(settings: @escaping @MainActor () -> ScreenSaverSettings) {
        self.settings = settings
    }

    /// Runs even with dimming off, because it can be switched on from a drawer while the screen saver is up.
    func start() {
        guard timer == nil else { return }
        lastActivity = Date()
        lastMouse = NSEvent.mouseLocation
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // The poll alone would start the fade up to half a second late.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.wakingEvents) { [weak self] event in
            MainActor.assumeIsolated { self?.noticeEvent(event) }
            return event
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
    }

    /// Someone is here: starts the idle time over and fades the light back in.
    func wake() {
        lastActivity = Date()
        tick()
    }

    /// A drawer opened or closed on some screen. Closing the last one starts the idle time over, at full light.
    func drawerChanged(isOpen: Bool) {
        openDrawers = max(openDrawers + (isOpen ? 1 : -1), 0)
        if openDrawers == 0 { lastActivity = Date() }
        tick()
    }

    private var isPreviewing: Bool { openDrawers > 0 && isPreviewWanted }

    private func noticeEvent(_ event: NSEvent) {
        guard light.brightness < 1 else { return }
        // A move event can arrive without the pointer moving, so `tick` compares the location itself.
        if event.type == .mouseMoved { tick() } else { wake() }
    }

    private func tick() {
        let now = Date()
        let mouse = NSEvent.mouseLocation
        if mouse != lastMouse {
            lastMouse = mouse
            lastActivity = now
        }
        let current = settings()
        let next = isPreviewing ? current.brightness(idle: .infinity) : current.brightness(idle: now.timeIntervalSince(lastActivity))
        let moved = light.moving(to: next, isPreviewing: isPreviewing)
        // Every write redraws all screens, so the steady value is only written once.
        if moved != light { light = moved }
    }
}

import AppKit
import QuartzCore
import SwiftUI
import SoundControlCore

/// Breaking glass over one screen, drawn on a clear panel above everything open.
/// It only draws on top, so it needs no Screen Recording permission.
@MainActor
final class CrackOverlay {
    private static let healDuration: TimeInterval = 0.8
    /// How dark the screen saver makes a photo behind its widgets.
    private static let photoDimming = 0.35

    private let panel: NSPanel
    private let scene: CrackScene
    private let screen: NSScreen
    private var photo: NSImage?
    private var photoTask: Task<Void, Never>?

    /// `origin` is where the glass breaks, from the screen's bottom left.
    init(screen: NSScreen, origin: CGPoint, saver: ScreenSaverSettings) {
        self.screen = screen
        scene = CrackScene(size: screen.frame.size, origin: origin, seed: .random(in: .min ... .max),
                           scale: screen.backingScaleFactor)
        panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Takes the clicks that taps make, so nothing underneath is pressed while the glass breaks.
        panel.ignoresMouseEvents = false
        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.layer = scene.root
        view.wantsLayer = true
        panel.contentView = view
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
        loadBackdrop(saver)
    }

    /// What the lock screen takes over from the hole, so nothing flickers between the two.
    var entrance: ScreenSaverEntrance {
        ScreenSaverEntrance(screenFrame: screen.frame, photo: photo)
    }

    func advance(to step: Int) { scene.advance(to: step) }

    /// Fades the break away and lets clicks through again at once.
    func heal() {
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.healDuration
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                self.close()
                // A full-screen picture and its layers are freed; give those pages back now.
                DispatchQueue.main.async { malloc_zone_pressure_relief(nil, 0) }
            }
        }
    }

    func close() {
        photoTask?.cancel()
        panel.contentView = nil
        panel.close()
    }

    /// The screen saver's own background: its photo, or a still of its colours.
    private func loadBackdrop(_ saver: ScreenSaverSettings) {
        switch saver.background {
        case .customImage, .desktopWallpaper:
            let wallpaper = saver.background == .desktopWallpaper
                ? NSWorkspace.shared.desktopImageURL(for: screen) : nil
            let isWallpaper = saver.background == .desktopWallpaper
            photoTask = Task { [weak self] in
                let image = await Task.detached(priority: .userInitiated) {
                    isWallpaper ? ScreenSaverBackgroundStore.loadDesktopWallpaper(at: wallpaper)
                        : ScreenSaverBackgroundStore.loadCustomImage()
                }.value
                guard !Task.isCancelled, let self, let image,
                      let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                self.photo = image
                self.scene.setBackdrop(picture, dimming: Self.photoDimming)
            }
        default:
            showStill(of: saver.background)
        }
    }

    private func showStill(of background: ScreenSaverBackground) {
        let renderer = ImageRenderer(content: ScreenSaverBackgroundView(background: background, customName: nil)
            .frame(width: screen.frame.width, height: screen.frame.height))
        // Smooth colours look the same at 1x for a quarter of the memory; only the stars need every pixel.
        renderer.scale = background == .cosmos ? screen.backingScaleFactor : 1
        if let picture = renderer.cgImage { scene.setBackdrop(picture, dimming: 0) }
    }
}

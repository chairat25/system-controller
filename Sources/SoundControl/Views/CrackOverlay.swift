import AppKit
import QuartzCore
import SoundControlCore

/// Cracks spreading over one screen from the tapped spot, drawn on a clear panel above everything open.
/// It only draws lines, so it needs no Screen Recording permission.
@MainActor
final class CrackOverlay {
    private static let spreadDuration: TimeInterval = 1.5
    /// The finished cracks stay a moment before the lock covers them.
    private static let holdDuration: TimeInterval = 0.35
    static let totalDuration = spreadDuration + holdDuration
    private static let dimOpacity: Float = 0.35

    private let panel: NSPanel

    /// `x` and `y` are the finger's place on the trackpad, 0...1 from the bottom left.
    init(screen: NSScreen, x: Double, y: Double) {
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
        view.layer = Self.layer(size: screen.frame.size, x: x, y: y, seed: .random(in: .min ... .max),
                                scale: screen.backingScaleFactor, isAnimated: true)
        view.wantsLayer = true
        panel.contentView = view
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
    }

    func close() {
        panel.contentView = nil
        panel.close()
    }

    /// The whole picture; with `isAnimated` off it shows the finished cracks, for checking the drawing.
    static func layer(size: CGSize, x: Double, y: Double, seed: UInt64, scale: CGFloat,
                      isAnimated: Bool) -> CALayer {
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: size)
        let dim = CALayer()
        dim.frame = root.frame
        dim.backgroundColor = NSColor.black.cgColor
        dim.opacity = dimOpacity
        if isAnimated {
            dim.add(animation("opacity", from: 0, to: dimOpacity, delay: 0, duration: spreadDuration), forKey: "dim")
        }
        root.addSublayer(dim)
        let origin = CrackPattern.origin(x: x, y: y, in: size)
        for line in CrackPattern.make(origin: origin, size: size, seed: seed) {
            let path = CGMutablePath()
            path.addLines(between: line.points)
            let width: CGFloat = line.kind == .ray ? 2.2 : 1.1
            // A dark edge under a bright one reads as glass on both light and dark windows.
            let edge = stroke(path, color: NSColor.black.withAlphaComponent(0.6), width: width + 2, scale: scale)
            edge.frame.origin = CGPoint(x: 1.5, y: -1.5)
            let shine = stroke(path, color: NSColor.white.withAlphaComponent(0.9), width: width, scale: scale)
            for layer in [edge, shine] {
                if isAnimated {
                    let grow = animation("strokeEnd", from: 0, to: 1, delay: line.start * spreadDuration,
                                         duration: (line.end - line.start) * spreadDuration)
                    layer.add(grow, forKey: "grow")
                }
                root.addSublayer(layer)
            }
        }
        return root
    }

    private static func stroke(_ path: CGPath, color: NSColor, width: CGFloat, scale: CGFloat) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.path = path
        layer.strokeColor = color.cgColor
        layer.fillColor = nil
        layer.lineWidth = width
        layer.lineJoin = .miter
        layer.contentsScale = scale
        return layer
    }

    private static func animation(_ keyPath: String, from: Float, to: Float, delay: TimeInterval,
                                  duration: TimeInterval) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.beginTime = CACurrentMediaTime() + delay
        animation.duration = duration
        // Holds the starting value until its turn, so a crack is not visible before it spreads.
        animation.fillMode = .backwards
        return animation
    }
}

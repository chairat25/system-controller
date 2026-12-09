import AppKit
import QuartzCore
import SoundControlCore

/// The layers of one breaking screen, and how they move from step to step: the glass cracks, a hole opens onto the
/// screen saver's background, the glass cracks further, and at the last step nothing is left of it.
@MainActor
final class CrackScene {
    static let spreadDuration: TimeInterval = 1.4
    private static let finalOpeningDuration: TimeInterval = 0.9
    private static let openingDuration: TimeInterval = 0.5
    private static let aftershockDuration: TimeInterval = 0.8
    private static let dimOpacity: Float = 0.22
    private static let flashDuration: TimeInterval = 0.22
    private static let shakeDuration: TimeInterval = 0.28
    private static let fallDurations: ClosedRange<Double> = 0.7...1.15
    private static let longestFallDelay = 0.12
    /// How long after the last step the screen is clear: the hole fully open and every piece gone.
    static let lockDelay = max(finalOpeningDuration, fallDurations.upperBound + longestFallDelay)
    /// How far the break has spread (share of the way to the farthest corner) at each moment (share of the
    /// spreading time): a sudden burst, then creeping.
    private static let burst: [(time: Double, spread: Double)] = [(0, 0.02), (0.07, 0.34), (0.3, 0.64), (1, 1)]
    private static let settle: [(time: Double, spread: Double)] = [(0, 0.01), (0.12, 0.11), (0.45, 0.4), (1, 1)]

    let root: CALayer
    private let size: CGSize
    private let scale: CGFloat
    private let seed: UInt64
    private let broken: GlassBreak
    private let hole: GlassHole
    /// What shows through the hole.
    private let backdrop: CALayer
    /// Everything that is still glass.
    private let glass: CALayer
    private let debris: CALayer
    private let backdropMask = CAShapeLayer()
    private let glassMask = CAShapeLayer()
    /// The broken edge around the hole: its shadow, its colour fringe and its bright face.
    private let rim: [CAShapeLayer]

    /// `origin` is where the glass breaks, from the bottom left.
    init(size: CGSize, origin: CGPoint, seed: UInt64, scale: CGFloat) {
        self.size = size
        self.scale = scale
        self.seed = seed
        broken = CrackPattern.make(origin: origin, size: size, seed: seed)
        hole = GlassHole(broken: broken, size: size, seed: seed)
        root = Self.container(size: size)
        backdrop = Self.container(size: size)
        glass = Self.container(size: size)
        debris = Self.container(size: size)
        rim = [Self.rimLayer(.black, alpha: 0.55, width: 9, offset: CGPoint(x: 3, y: -4)),
               Self.rimLayer(NSColor(red: 0.55, green: 0.85, blue: 1, alpha: 1), alpha: 0.5, width: 4,
                             offset: CGPoint(x: -1.5, y: 1.5)),
               Self.rimLayer(.white, alpha: 0.9, width: 1.6, offset: .zero)]
        build()
    }

    /// The picture behind the glass, darkened as the screen saver darkens a photo.
    func setBackdrop(_ image: CGImage, dimming: Double) {
        withoutActions {
            backdrop.contents = image
            backdrop.contentsGravity = .resizeAspectFill
            backdrop.masksToBounds = true
            backdrop.sublayers?.forEach { $0.removeFromSuperlayer() }
            let shade = Self.container(size: size)
            shade.backgroundColor = NSColor(white: 0, alpha: dimming).cgColor
            backdrop.addSublayer(shade)
        }
    }

    /// Opens the hole to `step`, dropping the glass that comes loose.
    func advance(to step: Int) {
        let outline = hole.outline(step: step)
        let isLast = step >= BreakStages.finalStep
        let duration = isLast ? Self.finalOpeningDuration : Self.openingDuration
        withoutActions {
            morph(backdropMask, to: Self.polygon(outline), duration: duration)
            morph(glassMask, to: outside(outline), duration: duration)
            let edge = Self.polygon(outline)
            for layer in rim {
                layer.opacity = 1
                morph(layer, to: edge, duration: duration)
            }
        }
        drop(hole.fallingPieces(step: step))
        if let point = hole.aftershock(step: step) { crackAgain(at: point, step: step) }
        glass.add(Self.shake(), forKey: "shake")
    }

    // MARK: - Building

    private func build() {
        let dim = Self.container(size: size)
        dim.backgroundColor = NSColor.black.cgColor
        dim.opacity = Self.dimOpacity
        let artwork = CrackArtwork(broken: broken, size: size, scale: scale)
        let settling = group(artwork.settling())
        let bursting = group(artwork.bursting())
        [settling, bursting, group(artwork.impact())].forEach(glass.addSublayer)

        let closed = hole.outline(step: 0)
        backdropMask.path = Self.polygon(closed)
        backdrop.backgroundColor = NSColor(red: 0.04, green: 0.05, blue: 0.16, alpha: 1).cgColor
        backdrop.mask = backdropMask
        glassMask.fillRule = .evenOdd
        glassMask.path = outside(closed)
        let holder = Self.container(size: size)
        holder.addSublayer(glass)
        holder.mask = glassMask
        rim.forEach {
            $0.path = Self.polygon(closed)
            $0.opacity = 0
        }
        ([dim, backdrop, holder] + rim + [debris]).forEach(root.addSublayer)

        dim.add(Self.keyframes("opacity", values: [0, Self.dimOpacity], times: [0, 1],
                               duration: Self.spreadDuration), forKey: "dim")
        bursting.mask = spreadingMask(broken, steps: Self.burst, duration: Self.spreadDuration)
        settling.mask = spreadingMask(broken, steps: Self.settle, duration: Self.spreadDuration)
        glass.add(Self.shake(), forKey: "shake")
        let flash = artwork.flash()
        flash.opacity = 0
        flash.add(Self.keyframes("opacity", values: [1, 0], times: [0, 1], duration: Self.flashDuration),
                  forKey: "flash")
        root.addSublayer(flash)
    }

    /// A smaller second blow: new cracks spreading from `point` over the glass that is left.
    private func crackAgain(at point: CGPoint, step: Int) {
        let second = CrackPattern.make(origin: point, size: size, seed: seed &+ UInt64(step))
        let artwork = CrackArtwork(broken: second, size: size, scale: scale)
        let cracks = group(artwork.settling() + artwork.bursting() + artwork.impact())
        withoutActions {
            cracks.mask = spreadingMask(second, steps: Self.burst, duration: Self.aftershockDuration)
            glass.addSublayer(cracks)
        }
    }

    /// Loose glass tumbles down and fades.
    private func drop(_ pieces: [[CGPoint]]) {
        let falling = Self.container(size: size)
        withoutActions { debris.addSublayer(falling) }
        CATransaction.begin()
        CATransaction.setCompletionBlock { falling.removeFromSuperlayer() }
        for points in pieces {
            let layer = piece(points)
            let duration = Double.random(in: Self.fallDurations)
            let end = CGPoint(x: layer.position.x + .random(in: -70...70),
                              y: layer.position.y - size.height * .random(in: 0.35...0.7))
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = NSValue(point: layer.position)
            move.toValue = NSValue(point: end)
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.toValue = Double.random(in: -1.8...1.8)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let fall = CAAnimationGroup()
            fall.animations = [move, turn, fade]
            fall.duration = duration
            fall.timingFunction = CAMediaTimingFunction(name: .easeIn)
            fall.beginTime = CACurrentMediaTime() + .random(in: 0...Self.longestFallDelay)
            fall.fillMode = .backwards
            layer.opacity = 0
            falling.addSublayer(layer)
            layer.add(fall, forKey: "fall")
        }
        CATransaction.commit()
    }

    /// One loose piece, placed by its middle so that it turns about itself.
    private func piece(_ points: [CGPoint]) -> CAShapeLayer {
        let count = CGFloat(points.count)
        let middle = CGPoint(x: points.map(\.x).reduce(0, +) / count, y: points.map(\.y).reduce(0, +) / count)
        let layer = CAShapeLayer()
        layer.position = middle
        layer.path = Self.polygon(points.map { CGPoint(x: $0.x - middle.x, y: $0.y - middle.y) })
        layer.fillColor = NSColor(white: 1, alpha: .random(in: 0.05...0.24)).cgColor
        layer.strokeColor = NSColor(white: 1, alpha: 0.7).cgColor
        layer.lineWidth = 0.9
        layer.contentsScale = scale
        return layer
    }

    // MARK: - Layers and animations

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    /// Changes a path, sliding from wherever it is now, also halfway through an earlier slide.
    private func morph(_ layer: CAShapeLayer, to path: CGPath, duration: TimeInterval) {
        let from = layer.presentation()?.path ?? layer.path
        layer.path = path
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = from
        animation.toValue = path
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.75, 0.25, 1)
        layer.add(animation, forKey: "path")
    }

    /// Everything but the hole: a frame far beyond the screen with the outline cut out of it.
    private func outside(_ outline: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        let margin = max(size.width, size.height) * 4
        path.addRect(CGRect(origin: .zero, size: size).insetBy(dx: -margin, dy: -margin))
        path.addPath(Self.polygon(outline))
        return path
    }

    private func group(_ layers: [CALayer]) -> CALayer {
        let group = Self.container(size: size)
        layers.forEach(group.addSublayer)
        return group
    }

    private static func polygon(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }

    private static func container(size: CGSize) -> CALayer {
        let layer = CALayer()
        layer.frame = CGRect(origin: .zero, size: size)
        return layer
    }

    private static func rimLayer(_ color: NSColor, alpha: CGFloat, width: CGFloat, offset: CGPoint) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.position = offset
        layer.fillColor = nil
        layer.strokeColor = color.withAlphaComponent(alpha).cgColor
        layer.lineWidth = width
        layer.lineJoin = .bevel
        return layer
    }

    /// A disc growing from the impact: the cracks show as far as it has reached.
    private func spreadingMask(_ broken: GlassBreak, steps: [(time: Double, spread: Double)],
                               duration: TimeInterval) -> CALayer {
        // A little past the farthest corner, so shadows and halos there are not clipped.
        let radius = broken.reach + 12
        let disc = CAShapeLayer()
        disc.path = CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2),
                           transform: nil)
        disc.position = broken.origin
        disc.add(Self.keyframes("transform.scale", values: steps.map { Float($0.spread) }, times: steps.map(\.time),
                                duration: duration), forKey: "spread")
        return disc
    }

    /// The blow jolts the glass for a moment.
    private static func shake() -> CAAnimation {
        let animation = CAKeyframeAnimation(keyPath: "position")
        animation.values = [(0, 0), (-9, 6), (7, -7), (-5, -3), (3, 3), (-1, 0), (0, 0)]
            .map { NSValue(point: NSPoint(x: $0.0, y: $0.1)) }
        animation.isAdditive = true
        animation.duration = shakeDuration
        return animation
    }

    private static func keyframes(_ keyPath: String, values: [Float], times: [Double],
                                  duration: TimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.keyTimes = times.map { NSNumber(value: $0) }
        animation.duration = duration
        return animation
    }
}

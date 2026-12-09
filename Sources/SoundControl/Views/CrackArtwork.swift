import AppKit
import QuartzCore
import SoundControlCore

/// Paints a `GlassBreak` as layers. Without the desktop's pixels there is no real refraction, so the depth
/// of broken glass comes from a dark edge, a cold colour fringe, a soft halo and a bright broken face.
/// Paths of one style share a layer, so a whole break stays at a few dozen layers.
@MainActor
struct CrackArtwork {
    let broken: GlassBreak
    let size: CGSize
    let scale: CGFloat

    /// Cracks that burst out from the impact.
    func bursting() -> [CALayer] {
        edges(of: broken.cracks.filter { $0.kind != .ring })
            + [fill(tapered(broken.cracks.filter { $0.kind == .glint }), white: 1, alpha: 0.85)]
    }

    /// The web and the tilted shards, which give way a moment after the rays.
    func settling() -> [CALayer] {
        shards() + edges(of: broken.cracks.filter { $0.kind == .ring })
    }

    /// The crushed spot, there from the first instant.
    func impact() -> [CALayer] {
        let haze = glow(radius: 140, alpha: 0.6)
        let crumbs = [(-1.0, -0.15, CGFloat(0), CGFloat(0.45)), (-0.15, 0.35, 1, 0.35),
                      (0.35, 0.7, 1, 0.6), (0.7, 1.01, 1, 0.92)].map { low, high, white, alpha in
            let path = polygons(broken.crumbs.filter { $0.tone >= low && $0.tone < high }.map(\.points))
            return fill(path, white: white, alpha: alpha)
        }
        let rims = stroke(polygons(broken.crumbs.map(\.points)), white: 1, alpha: 0.55, width: 0.5)
        return [haze] + crumbs + [rims]
    }

    /// The white flash of the blow itself.
    func flash() -> CALayer { glow(radius: 260, alpha: 0.85) }

    private func edges(of cracks: [GlassCrack]) -> [CALayer] {
        let lines = cracks.filter { $0.kind != .glint }
        let body = tapered(lines)
        let shadow = fill(tapered(lines, widened: 1.6), white: 0, alpha: 0.5)
        shadow.frame.origin = CGPoint(x: 2, y: -2)
        let fringe = shapeLayer(body)
        fringe.fillColor = NSColor(red: 0.55, green: 0.85, blue: 1, alpha: 0.4).cgColor
        fringe.frame.origin = CGPoint(x: -1.4, y: 1)
        let halo = stroke(centerlines(lines.filter { $0.startWidth > 2 }), white: 1, alpha: 0.09, width: 9)
        let faces = [(0.0, 0.55, CGFloat(0.5)), (0.55, 0.8, 0.75), (0.8, 1.01, 0.97)].map { low, high, alpha in
            fill(tapered(lines.filter { $0.brightness >= low && $0.brightness < high }), white: 1, alpha: alpha)
        }
        return [halo, shadow, fringe] + faces
    }

    private func shards() -> [CALayer] {
        let tones: [(Double, Double, CGFloat, CGFloat)] = [
            (-1, -0.5, 0, 0.34), (-0.5, 0, 0, 0.18), (0, 0.5, 1, 0.16), (0.5, 1.01, 1, 0.34)
        ]
        return tones.map { low, high, white, alpha in
            let path = polygons(broken.shards.filter { $0.tone >= low && $0.tone < high }.map(\.points))
            return fill(path, white: white, alpha: alpha)
        }
    }

    private func glow(radius: CGFloat, alpha: CGFloat) -> CALayer {
        let layer = CAGradientLayer()
        layer.type = .radial
        layer.frame = CGRect(x: broken.origin.x - radius, y: broken.origin.y - radius,
                             width: radius * 2, height: radius * 2)
        layer.startPoint = CGPoint(x: 0.5, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 1)
        layer.colors = [alpha, alpha * 0.35, 0].map { NSColor(white: 1, alpha: $0).cgColor }
        layer.locations = [0, 0.35, 1]
        return layer
    }

    // MARK: - Paths

    /// Each crack as a filled sliver, as wide as the crack at every point.
    private func tapered(_ cracks: [GlassCrack], widened: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        for crack in cracks {
            let count = crack.points.count
            let sides = crack.points.indices.map { index -> (CGPoint, CGPoint) in
                let before = crack.points[max(index - 1, 0)]
                let after = crack.points[min(index + 1, count - 1)]
                let length = max(hypot(after.x - before.x, after.y - before.y), 0.001)
                let share = CGFloat(index) / CGFloat(max(count - 1, 1))
                let half = (crack.startWidth + (crack.endWidth - crack.startWidth) * share + widened) / 2
                let normal = CGPoint(x: -(after.y - before.y) / length * half, y: (after.x - before.x) / length * half)
                let point = crack.points[index]
                return (CGPoint(x: point.x + normal.x, y: point.y + normal.y),
                        CGPoint(x: point.x - normal.x, y: point.y - normal.y))
            }
            path.addLines(between: sides.map(\.0) + sides.reversed().map(\.1))
            path.closeSubpath()
        }
        return path
    }

    private func centerlines(_ cracks: [GlassCrack]) -> CGPath {
        let path = CGMutablePath()
        cracks.forEach { path.addLines(between: $0.points) }
        return path
    }

    private func polygons(_ shapes: [[CGPoint]]) -> CGPath {
        let path = CGMutablePath()
        for points in shapes {
            path.addLines(between: points)
            path.closeSubpath()
        }
        return path
    }

    // MARK: - Layers

    private func shapeLayer(_ path: CGPath) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.frame = CGRect(origin: .zero, size: size)
        layer.path = path
        layer.contentsScale = scale
        layer.fillColor = nil
        return layer
    }

    private func fill(_ path: CGPath, white: CGFloat, alpha: CGFloat) -> CAShapeLayer {
        let layer = shapeLayer(path)
        layer.fillColor = NSColor(white: white, alpha: alpha).cgColor
        return layer
    }

    private func stroke(_ path: CGPath, white: CGFloat, alpha: CGFloat, width: CGFloat) -> CAShapeLayer {
        let layer = shapeLayer(path)
        layer.strokeColor = NSColor(white: white, alpha: alpha).cgColor
        layer.lineWidth = width
        return layer
    }
}

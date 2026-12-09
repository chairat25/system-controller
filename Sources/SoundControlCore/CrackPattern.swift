import CoreGraphics
import Foundation

/// Breaks a screen the way glass breaks under a blow: a crushed spot, uneven cracks bursting from it,
/// a web of polygonal shards around it, and splinters. The same seed always breaks the same way.
public enum CrackPattern {
    private static let rayCount = 32
    /// Radii of the web, in points. The inner turns are nearly whole, the outer ones mostly missing.
    private static let ringRadii: [CGFloat] = [12, 20, 30, 42, 56, 73, 94, 121, 158, 210, 285, 395]
    private static let ringChances = [0.97, 0.97, 0.96, 0.94, 0.91, 0.87, 0.8, 0.7, 0.58, 0.42, 0.28, 0.18]
    private static let shardChance = 0.4
    /// Further out, only the long cracks are left to join, into a few large plates.
    private static let plateRadii: [CGFloat] = [180, 260, 355, 480]
    private static let plateChances = [0.6, 0.5, 0.4, 0.3]
    private static let crumbCount = 260
    private static let crumbRadius: CGFloat = 56
    private static let hairCount = 90
    /// Neighbouring rays further apart than this (radians) are not joined, so no chord runs along an edge.
    private static let widestJoin = 0.9

    private struct Ray {
        let heading: Double
        let points: [CGPoint]
        let isLong: Bool
    }

    /// The pointer, given in the coordinates of all screens, as a point on the screen with `frame`.
    public static func origin(pointer: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: pointer.x - frame.minX, y: pointer.y - frame.minY)
    }

    public static func make(origin: CGPoint, size: CGSize, seed: UInt64) -> GlassBreak {
        let bounds = CGRect(origin: .zero, size: size)
        let center = clamp(origin, to: bounds)
        let reach = hypot(max(center.x, size.width - center.x), max(center.y, size.height - center.y))
        var random = SeededGenerator(seed: seed)
        guard size.width > 0, size.height > 0 else {
            return GlassBreak(origin: center, reach: 0, cracks: [], shards: [], crumbs: [])
        }
        let rays = makeRays(from: center, in: bounds, using: &random)
        let web = makeWeb(across: rays, radii: ringRadii, chances: ringChances, using: &random)
        let plates = makeWeb(across: rays.filter(\.isLong), radii: plateRadii, chances: plateChances,
                             using: &random)
        let cracks = rays.map { crack(for: $0, using: &random) }
            + web.cracks
            + plates.cracks
            + splinters(off: rays, in: bounds, using: &random)
            + glints(on: rays, using: &random)
            + hairs(around: center, in: bounds, using: &random)
        // A large plate at full strength looks like a flat patch, so it only catches a little light.
        let faint = plates.shards.map { GlassShard(points: $0.points, tone: $0.tone * 0.4) }
        return GlassBreak(origin: center, reach: reach, cracks: cracks, shards: web.shards + faint,
                          crumbs: crumbs(around: center, in: bounds, using: &random))
    }

    // MARK: - Rays

    /// Unevenly spread around the impact, sorted by direction. A blow on an edge only breaks inwards.
    private static func makeRays(from center: CGPoint, in bounds: CGRect,
                                 using random: inout SeededGenerator) -> [Ray] {
        let probe: CGFloat = 2
        let inward = (0..<360).map { Double($0) * .pi / 180 }.filter { angle in
            bounds.contains(CGPoint(x: center.x + probe * cos(angle), y: center.y + probe * sin(angle)))
        }
        guard !inward.isEmpty else { return [] }
        return (0..<rayCount).map { index in
            let slot = (Double(index) + 0.5 + Double.random(in: -0.46...0.46, using: &random)) / Double(rayCount)
            let heading = inward[min(max(Int(slot * Double(inward.count)), 0), inward.count - 1)]
            // Every other ray or so runs right across the screen; the rest die out on the way.
            let isLong = index % 2 == 0 || Double.random(in: 0...1, using: &random) < 0.12
            let limit = isLong ? .greatestFiniteMagnitude : CGFloat.random(in: 70...360, using: &random)
            return Ray(heading: heading,
                       points: walk(from: center, heading: heading, limit: limit, in: bounds, using: &random),
                       isLong: isLong)
        }
    }

    /// Nearly straight with small kinks, in steps that lengthen away from the impact.
    private static func walk(from center: CGPoint, heading: Double, limit: CGFloat, in bounds: CGRect,
                             using random: inout SeededGenerator) -> [CGPoint] {
        var points = [center]
        var travelled: CGFloat = 0
        var drift = 0.0
        while travelled < limit, points.count < 400 {
            let previous = points[points.count - 1]
            let step = min(14 + travelled * 0.16, 85) * CGFloat.random(in: 0.5...1.5, using: &random)
            // The drift is pulled back towards the heading, so a crack wanders without curling.
            drift = drift * 0.5 + Double.random(in: -0.17...0.17, using: &random)
            // The first step keeps the heading: from a blow on an edge, a kink could point off the screen.
            let angle = points.count == 1 ? heading : heading + drift
            let next = CGPoint(x: previous.x + step * cos(angle), y: previous.y + step * sin(angle))
            guard next.x > bounds.minX, next.x < bounds.maxX, next.y > bounds.minY, next.y < bounds.maxY else {
                points.append(exit(from: previous, towards: next, in: bounds))
                return points
            }
            points.append(next)
            travelled += step
        }
        return points
    }

    private static func crack(for ray: Ray, using random: inout SeededGenerator) -> GlassCrack {
        let width = CGFloat.random(in: ray.isLong ? 2.3...4.2 : 1.3...2.5, using: &random)
        return GlassCrack(kind: .ray, points: ray.points, startWidth: width,
                          endWidth: ray.isLong ? width * 0.22 : 0,
                          brightness: Double.random(in: 0.55...1, using: &random))
    }

    // MARK: - Web

    private static func makeWeb(across rays: [Ray], radii: [CGFloat], chances: [Double],
                                using random: inout SeededGenerator)
        -> (cracks: [GlassCrack], shards: [GlassShard]) {
        var cracks: [GlassCrack] = []
        var shards: [GlassShard] = []
        for index in rays.indices {
            let ray = rays[index]
            let next = rays[(index + 1) % rays.count]
            let turn = (next.heading - ray.heading + 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
            guard turn <= widestJoin else { continue }
            var inner: (CGPoint, CGPoint)?
            for (radius, chance) in zip(radii, chances) {
                let near = point(at: radius * CGFloat.random(in: 0.8...1.2, using: &random), along: ray.points)
                let far = point(at: radius * CGFloat.random(in: 0.8...1.2, using: &random), along: next.points)
                guard let near, let far, Double.random(in: 0...1, using: &random) < chance else {
                    inner = nil
                    continue
                }
                cracks.append(chord(from: near, to: far, radius: radius, using: &random))
                if let inner, Double.random(in: 0...1, using: &random) < shardChance {
                    shards.append(GlassShard(points: [inner.0, near, far, inner.1],
                                             tone: Double.random(in: -1...1, using: &random)))
                }
                inner = (near, far)
            }
        }
        return (cracks, shards)
    }

    /// Straight, or broken once near the middle.
    private static func chord(from near: CGPoint, to far: CGPoint, radius: CGFloat,
                              using random: inout SeededGenerator) -> GlassCrack {
        let share = CGFloat.random(in: 0.35...0.65, using: &random)
        let bend = CGFloat.random(in: -0.1...0.1, using: &random)
        let middle = CGPoint(x: near.x + (far.x - near.x) * share - (far.y - near.y) * bend,
                             y: near.y + (far.y - near.y) * share + (far.x - near.x) * bend)
        // A kink could leave the screen when both ends lie on its edge, so it stays between them there.
        let kink = CGPoint(x: min(max(middle.x, min(near.x, far.x)), max(near.x, far.x)),
                           y: min(max(middle.y, min(near.y, far.y)), max(near.y, far.y)))
        let width = max(2.8 - radius / 190, 1) * CGFloat.random(in: 0.7...1.3, using: &random)
        return GlassCrack(kind: .ring, points: [near, kink, far], startWidth: width, endWidth: width * 0.65,
                          brightness: Double.random(in: 0.55...1, using: &random))
    }

    // MARK: - Splinters, glints and crumbs

    private static func splinters(off rays: [Ray], in bounds: CGRect,
                                  using random: inout SeededGenerator) -> [GlassCrack] {
        rays.flatMap { ray -> [GlassCrack] in
            guard ray.points.count > 2 else { return [] }
            return (0..<(ray.isLong ? 6 : 2)).map { _ -> GlassCrack in
                let index = Int.random(in: 1..<(ray.points.count - 1), using: &random)
                let from = ray.points[index]
                let side: Double = Bool.random(using: &random) ? 1 : -1
                let angle = ray.heading + side * Double.random(in: 0.25...0.8, using: &random)
                let length = CGFloat.random(in: 18...120, using: &random)
                let bent = angle + side * Double.random(in: -0.1...0.25, using: &random)
                let middle = clamp(CGPoint(x: from.x + length * 0.55 * cos(angle),
                                           y: from.y + length * 0.55 * sin(angle)), to: bounds)
                let tip = clamp(CGPoint(x: middle.x + length * 0.45 * cos(bent),
                                        y: middle.y + length * 0.45 * sin(bent)), to: bounds)
                return GlassCrack(kind: .splinter, points: [from, middle, tip],
                                  startWidth: CGFloat.random(in: 0.8...1.6, using: &random), endWidth: 0,
                                  brightness: Double.random(in: 0.3...0.8, using: &random))
            }
        }
    }

    private static func glints(on rays: [Ray], using random: inout SeededGenerator) -> [GlassCrack] {
        rays.filter { $0.isLong && $0.points.count > 3 }.flatMap { ray -> [GlassCrack] in
            (0..<2).map { _ -> GlassCrack in
                let index = Int.random(in: 0..<(ray.points.count - 2), using: &random)
                return GlassCrack(kind: .glint, points: Array(ray.points[index...(index + 1)]),
                                  startWidth: CGFloat.random(in: 2.5...5.5, using: &random), endWidth: 0,
                                  brightness: 1)
            }
        }
    }

    /// Hairline cracks that frost the glass around the impact.
    private static func hairs(around center: CGPoint, in bounds: CGRect,
                              using random: inout SeededGenerator) -> [GlassCrack] {
        (0..<hairCount).map { _ -> GlassCrack in
            let angle = Double.random(in: 0...(2 * .pi), using: &random)
            let from = CGFloat.random(in: 4...45, using: &random)
            let to = from + CGFloat.random(in: 8...55, using: &random)
            let skew = angle + Double.random(in: -0.35...0.35, using: &random)
            let start = clamp(CGPoint(x: center.x + from * cos(angle), y: center.y + from * sin(angle)), to: bounds)
            let end = clamp(CGPoint(x: center.x + to * cos(skew), y: center.y + to * sin(skew)), to: bounds)
            return GlassCrack(kind: .splinter, points: [start, end],
                              startWidth: CGFloat.random(in: 0.5...1.2, using: &random), endWidth: 0,
                              brightness: Double.random(in: 0.6...1, using: &random))
        }
    }

    /// Small triangles, packed tightest at the very centre.
    private static func crumbs(around center: CGPoint, in bounds: CGRect,
                               using random: inout SeededGenerator) -> [GlassShard] {
        (0..<crumbCount).map { _ -> GlassShard in
            let distance = crumbRadius * pow(CGFloat.random(in: 0...1, using: &random), 1.7)
            let angle = Double.random(in: 0...(2 * .pi), using: &random)
            let middle = CGPoint(x: center.x + distance * cos(angle), y: center.y + distance * sin(angle))
            let first = Double.random(in: 0...(2 * .pi), using: &random)
            let corners = (0..<3).map { corner -> CGPoint in
                let turn = first + Double(corner) * 2 * .pi / 3
                let spread = CGFloat.random(in: 1.5...8, using: &random)
                return clamp(CGPoint(x: middle.x + spread * cos(turn), y: middle.y + spread * sin(turn)), to: bounds)
            }
            return GlassShard(points: corners, tone: Double.random(in: -0.6...1, using: &random))
        }
    }

    // MARK: - Geometry

    /// The point `distance` along a path, or nil when the path ends before it.
    static func point(at distance: CGFloat, along points: [CGPoint]) -> CGPoint? {
        var remaining = distance
        for (from, to) in zip(points, points.dropFirst()) {
            let step = hypot(to.x - from.x, to.y - from.y)
            if remaining <= step, step > 0 {
                let share = remaining / step
                return CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share)
            }
            remaining -= step
        }
        return nil
    }

    /// Where the segment from a point inside `bounds` crosses its edge.
    private static func exit(from inside: CGPoint, towards outside: CGPoint, in bounds: CGRect) -> CGPoint {
        let dx = outside.x - inside.x
        let dy = outside.y - inside.y
        var share: CGFloat = 1
        if dx > 0 { share = min(share, (bounds.maxX - inside.x) / dx) }
        if dx < 0 { share = min(share, (bounds.minX - inside.x) / dx) }
        if dy > 0 { share = min(share, (bounds.maxY - inside.y) / dy) }
        if dy < 0 { share = min(share, (bounds.minY - inside.y) / dy) }
        return clamp(CGPoint(x: inside.x + dx * share, y: inside.y + dy * share), to: bounds)
    }

    private static func clamp(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
    }
}

/// SplitMix64: small, fast and repeatable.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

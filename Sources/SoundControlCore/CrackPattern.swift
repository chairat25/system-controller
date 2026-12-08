import CoreGraphics
import Foundation

/// One crack in the glass, drawn from its first point to its last between `start` and `end`
/// (both shares of the whole animation).
public struct CrackLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Runs from the tap to the edge of the screen.
        case ray
        /// Splits off a ray.
        case branch
        /// Joins two neighbouring rays around the tap.
        case ring
    }

    public let kind: Kind
    public let points: [CGPoint]
    public let start: Double
    public let end: Double
}

/// Broken glass spreading from one point. The same seed always draws the same cracks.
public enum CrackPattern {
    private static let rayCount = 14
    private static let stepLength: CGFloat = 70
    private static let angleJitter = 0.28
    private static let wander = 0.22
    private static let branchesPerRay = 2
    private static let branchLength: CGFloat = 130
    /// Ring radii as shares of the longest ray.
    private static let ringShares = [0.07, 0.16, 0.3]
    private static let ringDuration = 0.06

    /// The screen point under a finger at `x`, `y` (0...1 from the bottom left, as the trackpad reports it).
    public static func origin(x: Double, y: Double, in size: CGSize) -> CGPoint {
        CGPoint(x: min(max(x, 0), 1) * size.width, y: min(max(y, 0), 1) * size.height)
    }

    public static func make(origin: CGPoint, size: CGSize, seed: UInt64) -> [CrackLine] {
        guard size.width > 0, size.height > 0 else { return [] }
        let bounds = CGRect(origin: .zero, size: size)
        let center = clamp(origin, to: bounds)
        var random = SeededGenerator(seed: seed)
        let paths = rayPaths(from: center, in: bounds, using: &random)
        let longest = paths.map(length).max() ?? 0
        guard longest > 0 else { return [] }
        let rays = paths.map { CrackLine(kind: .ray, points: $0, start: 0, end: Double(length($0) / longest)) }
        let side = branches(of: paths, longest: longest, in: bounds, using: &random)
        return rays + side + rings(across: paths, longest: longest, using: &random)
    }

    /// Spread evenly around the tap. A tap on an edge keeps only the directions that lead into the screen.
    private static func rayPaths(from center: CGPoint, in bounds: CGRect,
                                 using random: inout SeededGenerator) -> [[CGPoint]] {
        let probe: CGFloat = 2
        let candidates = (0..<360).map { Double($0) * .pi / 180 }.filter { angle in
            bounds.contains(CGPoint(x: center.x + probe * cos(angle), y: center.y + probe * sin(angle)))
        }
        guard !candidates.isEmpty else { return [] }
        return (0..<rayCount).map { index in
            let slot = Double(index) + 0.5 + Double.random(in: -angleJitter...angleJitter, using: &random)
            let position = Int(slot / Double(rayCount) * Double(candidates.count))
            let heading = candidates[min(max(position, 0), candidates.count - 1)]
            return walk(from: center, heading: heading, in: bounds, using: &random)
        }
    }

    /// Steps outwards, wobbling around the heading, until it reaches an edge.
    private static func walk(from center: CGPoint, heading: Double, in bounds: CGRect,
                             using random: inout SeededGenerator) -> [CGPoint] {
        var points = [center]
        let maxSteps = Int((bounds.width + bounds.height) * 2 / stepLength) + 1
        for _ in 0..<maxSteps {
            let previous = points[points.count - 1]
            // The first step keeps the heading: from a tap on an edge, a wobble could point straight off the screen.
            let wobble = Double.random(in: -wander...wander, using: &random)
            let angle = points.count == 1 ? heading : heading + wobble
            let step = stepLength * CGFloat.random(in: 0.6...1.4, using: &random)
            let next = CGPoint(x: previous.x + step * cos(angle), y: previous.y + step * sin(angle))
            guard next.x > bounds.minX, next.x < bounds.maxX, next.y > bounds.minY, next.y < bounds.maxY else {
                points.append(exit(from: previous, towards: next, in: bounds))
                return points
            }
            points.append(next)
        }
        return points
    }

    private static func branches(of paths: [[CGPoint]], longest: CGFloat, in bounds: CGRect,
                                 using random: inout SeededGenerator) -> [CrackLine] {
        paths.flatMap { path -> [CrackLine] in
            guard path.count > 2 else { return [] }
            return (0..<branchesPerRay).compactMap { _ -> CrackLine? in
                let index = Int.random(in: 1..<(path.count - 1), using: &random)
                let from = path[index]
                let along = atan2(path[index + 1].y - from.y, path[index + 1].x - from.x)
                let side: Double = Bool.random(using: &random) ? 1 : -1
                let angle = Double(along) + side * Double.random(in: 0.5...1.1, using: &random)
                let reach = branchLength * CGFloat.random(in: 0.4...1, using: &random)
                let tip = clamp(CGPoint(x: from.x + reach * cos(angle), y: from.y + reach * sin(angle)), to: bounds)
                let start = Double(length(Array(path[0...index])) / longest)
                let end = min(start + Double(hypot(tip.x - from.x, tip.y - from.y) / longest), 1)
                guard start < end else { return nil }
                return CrackLine(kind: .branch, points: [from, tip], start: start, end: end)
            }
        }
    }

    private static func rings(across paths: [[CGPoint]], longest: CGFloat,
                              using random: inout SeededGenerator) -> [CrackLine] {
        ringShares.flatMap { share -> [CrackLine] in
            let radius = longest * CGFloat(share)
            return paths.indices.compactMap { index -> CrackLine? in
                // Leave gaps, so the rings look broken rather than drawn with a compass.
                guard Double.random(in: 0...1, using: &random) < 0.75 else { return nil }
                let near = point(at: radius * CGFloat.random(in: 0.85...1.15, using: &random), along: paths[index])
                let neighbour = paths[(index + 1) % paths.count]
                let far = point(at: radius * CGFloat.random(in: 0.85...1.15, using: &random), along: neighbour)
                guard near != far else { return nil }
                return CrackLine(kind: .ring, points: [near, far], start: share, end: share + ringDuration)
            }
        }
    }

    private static func length(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// The point `distance` along a path, or its end when the path is shorter.
    private static func point(at distance: CGFloat, along points: [CGPoint]) -> CGPoint {
        var remaining = distance
        for (from, to) in zip(points, points.dropFirst()) {
            let step = hypot(to.x - from.x, to.y - from.y)
            if remaining <= step, step > 0 {
                let share = remaining / step
                return CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share)
            }
            remaining -= step
        }
        return points[points.count - 1]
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
private struct SeededGenerator: RandomNumberGenerator {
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

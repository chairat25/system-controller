import CoreGraphics
import Foundation

/// The hole that opens where the glass broke. Its corners sit on the cracks, and each step pushes the same
/// corners further out, so one outline morphs into the next and the glass between them can fall away.
public struct GlassHole: Equatable, Sendable {
    private struct Spoke: Equatable, Sendable {
        let angle: Double
        /// The crack this corner slides along, empty between cracks.
        let crack: [CGPoint]
        /// Uneven reach makes the edge jagged.
        let stretch: CGFloat
    }

    /// Cracks further apart than this get extra corners between them, so the edge stays a ring.
    private static let widestGap = Double.pi / 12
    private static let stretches: ClosedRange<CGFloat> = 0.72...1.15
    /// Far enough past the farthest corner that even the shortest spoke clears the screen.
    private static let clearingShare: CGFloat = 1.7
    /// Pieces longer than this break in two as they fall.
    private static let longestPiece: CGFloat = 150

    private let origin: CGPoint
    private let bounds: CGRect
    private let reach: CGFloat
    private let spokes: [Spoke]

    public init(broken: GlassBreak, size: CGSize, seed: UInt64) {
        origin = broken.origin
        bounds = CGRect(origin: .zero, size: size)
        reach = broken.reach
        var random = SeededGenerator(seed: seed &+ 1)
        let cracks = broken.cracks.filter { $0.kind == .ray && $0.points.count > 1 }.map { crack -> Spoke in
            let heading = atan2(crack.points[1].y - broken.origin.y, crack.points[1].x - broken.origin.x)
            return Spoke(angle: Self.turn(Double(heading)), crack: crack.points,
                         stretch: .random(in: Self.stretches, using: &random))
        }.sorted { $0.angle < $1.angle }
        spokes = Self.filled(cracks, using: &random)
    }

    /// The corners at `step`, all of them on the impact while the glass is whole.
    public func outline(step: Int) -> [CGPoint] {
        let radius = radius(step: step)
        return spokes.map { spoke in
            let distance = radius * spoke.stretch
            if distance == 0 { return origin }
            return CrackPattern.point(at: distance, along: spoke.crack)
                ?? CGPoint(x: origin.x + distance * cos(spoke.angle), y: origin.y + distance * sin(spoke.angle))
        }
    }

    /// The glass that comes loose going from the step before to `step`, leaving out what is off screen.
    public func fallingPieces(step: Int) -> [[CGPoint]] {
        guard step > 0 else { return [] }
        let inner = outline(step: step - 1)
        let outer = outline(step: step)
        return inner.indices.flatMap { index -> [[CGPoint]] in
            let next = (index + 1) % inner.count
            let near = (inner[index], inner[next])
            let far = (outer[index], outer[next])
            // From the whole glass the inner edge is a single point, which makes a triangle.
            let ring = { (a: (CGPoint, CGPoint), b: (CGPoint, CGPoint)) -> [CGPoint] in
                a.0 == a.1 ? [a.0, b.1, b.0] : [a.0, a.1, b.1, b.0]
            }
            guard hypot(far.0.x - near.0.x, far.0.y - near.0.y) > Self.longestPiece else { return [ring(near, far)] }
            let middle = (Self.midpoint(near.0, far.0), Self.midpoint(near.1, far.1))
            return [ring(near, middle), ring(middle, far)]
        }.filter { piece in
            let box = piece.dropFirst().reduce(CGRect(origin: piece[0], size: .zero)) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
            return box.intersects(bounds)
        }
    }

    /// Where the glass cracks anew in the third phase: halfway from the hole to one of the far corners.
    public func aftershock(step: Int) -> CGPoint? {
        guard let rank = [3: 0, 4: 1][step] else { return nil }
        let inset = bounds.insetBy(dx: min(30, bounds.width / 4), dy: min(30, bounds.height / 4))
        let corners = [CGPoint(x: inset.minX, y: inset.minY), CGPoint(x: inset.maxX, y: inset.minY),
                       CGPoint(x: inset.minX, y: inset.maxY), CGPoint(x: inset.maxX, y: inset.maxY)]
            .sorted { hypot($0.x - origin.x, $0.y - origin.y) > hypot($1.x - origin.x, $1.y - origin.y) }
        let corner = corners[rank]
        let length = max(hypot(corner.x - origin.x, corner.y - origin.y), 1)
        let edge = radius(step: step - 1) * Self.stretches.upperBound
        let share = min((edge + length) / 2 / length, 1)
        return CGPoint(x: origin.x + (corner.x - origin.x) * share, y: origin.y + (corner.y - origin.y) * share)
    }

    private func radius(step: Int) -> CGFloat {
        switch step {
        case ...0: 0
        case 1: 95
        case 2: 190
        case 3: max(320, reach * 0.4)
        case 4: max(500, reach * 0.65)
        default: max(900, reach * Self.clearingShare)
        }
    }

    private static func filled(_ cracks: [Spoke], using random: inout SeededGenerator) -> [Spoke] {
        guard let first = cracks.first else { return [] }
        let following = cracks.dropFirst() + [first]
        return zip(cracks, following).flatMap { spoke, next -> [Spoke] in
            let gap = turn(next.angle - spoke.angle)
            let parts = max(Int((gap / widestGap).rounded(.up)), 1)
            let between = (1..<parts).map { part in
                Spoke(angle: turn(spoke.angle + gap * Double(part) / Double(parts)), crack: [],
                      stretch: .random(in: stretches, using: &random))
            }
            return [spoke] + between
        }
    }

    /// An angle brought into 0..<2π.
    private static func turn(_ angle: Double) -> Double {
        let remainder = angle.truncatingRemainder(dividingBy: 2 * .pi)
        return remainder < 0 ? remainder + 2 * .pi : remainder
    }

    private static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }
}

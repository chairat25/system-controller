import CoreGraphics
import Foundation
import Testing
@testable import SoundControlCore

@Suite("Glass hole")
struct GlassHoleTests {
    private let size = CGSize(width: 1512, height: 982)

    private static let origins = [CGPoint(x: 756, y: 491), CGPoint(x: 0, y: 982), CGPoint(x: 1500, y: 10),
                                  CGPoint(x: 400, y: 0)]

    private func hole(at origin: CGPoint, seed: UInt64 = 7) -> GlassHole {
        GlassHole(broken: CrackPattern.make(origin: origin, size: size, seed: seed), size: size, seed: seed)
    }

    private func path(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    @Test("there is no hole until the first step, and every step has as many corners so it can morph",
          arguments: origins)
    func morphable(origin: CGPoint) {
        let hole = hole(at: origin)
        let closed = hole.outline(step: 0)
        #expect(closed.count >= 24)
        #expect(closed.allSatisfy { $0 == origin })
        #expect((1...BreakStages.finalStep).allSatisfy { hole.outline(step: $0).count == closed.count })
    }

    @Test("each step opens the hole wider than the one before", arguments: origins)
    func grows(origin: CGPoint) {
        let hole = hole(at: origin)
        for step in 2...BreakStages.finalStep {
            let pairs = zip(hole.outline(step: step - 1), hole.outline(step: step))
            #expect(pairs.allSatisfy { distance($0, origin) < distance($1, origin) })
        }
    }

    @Test("the first hole is a small one around the impact", arguments: origins)
    func startsSmall(origin: CGPoint) {
        #expect(hole(at: origin).outline(step: 1).allSatisfy { distance($0, origin) < 130 })
    }

    @Test("the last step takes the whole screen away", arguments: origins, [UInt64(1), 7, 99])
    func clearsTheScreen(origin: CGPoint, seed: UInt64) {
        let open = path(hole(at: origin, seed: seed).outline(step: BreakStages.finalStep))
        let samples = stride(from: CGFloat(1), to: size.width, by: 50).flatMap { x in
            stride(from: CGFloat(1), to: size.height, by: 50).map { CGPoint(x: x, y: $0) }
        } + [CGPoint(x: size.width - 1, y: size.height - 1), CGPoint(x: 1, y: size.height - 1),
             CGPoint(x: size.width - 1, y: 1)]
        #expect(samples.allSatisfy { open.contains($0) })
    }

    @Test("glass falls out of every step, only from what shows on screen", arguments: origins)
    func fallingPieces(origin: CGPoint) {
        let hole = hole(at: origin)
        let screen = CGRect(origin: .zero, size: size)
        #expect(hole.fallingPieces(step: 0).isEmpty)
        for step in 1...BreakStages.finalStep {
            let pieces = hole.fallingPieces(step: step)
            #expect(!pieces.isEmpty)
            #expect(pieces.allSatisfy { $0.count >= 3 && path($0).boundingBox.intersects(screen) })
        }
    }

    @Test("only the third phase cracks the glass again, on screen and beyond the hole")
    func aftershocks() {
        let origin = Self.origins[0]
        let hole = hole(at: origin)
        #expect([0, 1, 2, 5].allSatisfy { hole.aftershock(step: $0) == nil })
        for step in [3, 4] {
            let point = hole.aftershock(step: step)
            #expect(point.map { CGRect(origin: .zero, size: size).contains($0) } == true)
            let widest = hole.outline(step: step - 1).map { distance($0, origin) }.max() ?? 0
            #expect(point.map { distance($0, origin) > widest } == true)
        }
        #expect(hole.aftershock(step: 3) != hole.aftershock(step: 4))
    }

    @Test("the same seed opens the same way")
    func seeded() {
        #expect(hole(at: Self.origins[0]).outline(step: 3) == hole(at: Self.origins[0]).outline(step: 3))
        #expect(hole(at: Self.origins[0]).outline(step: 3) != hole(at: Self.origins[0], seed: 8).outline(step: 3))
    }
}

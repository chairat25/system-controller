import CoreGraphics
import Foundation
import Testing
@testable import SoundControlCore

@Suite("Crack pattern")
struct CrackPatternTests {
    private let size = CGSize(width: 1512, height: 982)

    private static let origins = [CGPoint(x: 756, y: 491), CGPoint(x: 0, y: 982), CGPoint(x: 1500, y: 10)]

    private func onEdge(_ point: CGPoint) -> Bool {
        point.x <= 0.5 || point.x >= size.width - 0.5 || point.y <= 0.5 || point.y >= size.height - 0.5
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    @Test("long and short cracks all burst from the impact, the long ones to an edge", arguments: origins)
    func radials(origin: CGPoint) {
        let rays = CrackPattern.make(origin: origin, size: size, seed: 7).cracks.filter { $0.kind == .ray }
        #expect(rays.count >= 18)
        #expect(rays.allSatisfy { $0.points.first == origin })
        let reaching = rays.filter { onEdge($0.points.last!) }
        #expect(reaching.count >= 8)
        #expect(reaching.count < rays.count)
    }

    @Test("cracks thin out away from the impact")
    func taper() {
        let cracks = CrackPattern.make(origin: Self.origins[0], size: size, seed: 7).cracks
        for crack in cracks where crack.kind == .ray || crack.kind == .splinter {
            #expect(crack.startWidth > crack.endWidth && crack.endWidth >= 0)
        }
    }

    @Test("the web of shards is dense around the impact and sparse far out")
    func web() {
        let origin = Self.origins[0]
        let result = CrackPattern.make(origin: origin, size: size, seed: 7)
        let rings = result.cracks.filter { $0.kind == .ring }
        let near = rings.filter { distance($0.points[0], origin) < 100 }.count
        let far = rings.filter { distance($0.points[0], origin) > 220 }.count
        #expect(near > far)
        #expect(result.shards.count >= 5)
        #expect(result.shards.allSatisfy { $0.points.count >= 3 && (-1...1).contains($0.tone) })
    }

    @Test("the glass is crushed to crumbs right at the impact")
    func crushed() {
        let origin = Self.origins[0]
        let crumbs = CrackPattern.make(origin: origin, size: size, seed: 7).crumbs
        #expect(crumbs.count >= 60)
        #expect(crumbs.allSatisfy { crumb in crumb.points.allSatisfy { distance($0, origin) < 70 } })
    }

    @Test("everything stays on the screen", arguments: origins)
    func staysInside(origin: CGPoint) {
        let result = CrackPattern.make(origin: origin, size: size, seed: 11)
        let points = result.cracks.flatMap(\.points) + (result.shards + result.crumbs).flatMap(\.points)
        #expect(result.cracks.allSatisfy { $0.points.count >= 2 })
        #expect(points.allSatisfy { $0.x >= 0 && $0.x <= size.width && $0.y >= 0 && $0.y <= size.height })
        #expect(points.allSatisfy { distance($0, result.origin) <= result.reach + 0.5 })
    }

    @Test("the same seed breaks the same way, another seed differently")
    func seeded() {
        let origin = Self.origins[0]
        #expect(CrackPattern.make(origin: origin, size: size, seed: 5)
                == CrackPattern.make(origin: origin, size: size, seed: 5))
        #expect(CrackPattern.make(origin: origin, size: size, seed: 5)
                != CrackPattern.make(origin: origin, size: size, seed: 6))
    }

    @Test("an empty screen has nothing to break, and an impact off screen is pulled back on")
    func edges() {
        let empty = CrackPattern.make(origin: .zero, size: .zero, seed: 1)
        #expect(empty.cracks.isEmpty && empty.shards.isEmpty && empty.crumbs.isEmpty)
        let outside = CrackPattern.make(origin: CGPoint(x: -50, y: 5000), size: size, seed: 1)
        #expect(outside.origin == CGPoint(x: 0, y: size.height))
        #expect(!outside.cracks.isEmpty)
    }

    @Test("cracks where the pointer rests, also on a screen left of or below the main one")
    func maps() {
        let main = CGRect(origin: .zero, size: size)
        #expect(CrackPattern.origin(pointer: CGPoint(x: 300, y: 700), in: main) == CGPoint(x: 300, y: 700))
        let left = CGRect(x: -1920, y: -98, width: 1920, height: 1080)
        #expect(CrackPattern.origin(pointer: CGPoint(x: -1900, y: 2), in: left) == CGPoint(x: 20, y: 100))
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import SoundControlCore

@Suite("Crack pattern")
struct CrackPatternTests {
    private let size = CGSize(width: 1512, height: 982)

    private static let origins = [CGPoint(x: 756, y: 491), CGPoint(x: 0, y: 982), CGPoint(x: 1500, y: 10)]

    @Test("every main crack starts where the tap was and runs to an edge", arguments: origins)
    func startsAtTheTap(origin: CGPoint) {
        let rays = CrackPattern.make(origin: origin, size: size, seed: 7).filter { $0.kind == .ray }
        #expect(rays.count >= 10)
        for ray in rays {
            #expect(ray.points.first == origin)
            #expect(ray.start == 0)
            let end = ray.points.last!
            #expect(end.x <= 0.5 || end.x >= size.width - 0.5 || end.y <= 0.5 || end.y >= size.height - 0.5)
        }
    }

    @Test("stays on the screen and grows within the animation", arguments: origins)
    func staysInside(origin: CGPoint) {
        for line in CrackPattern.make(origin: origin, size: size, seed: 11) {
            #expect(line.points.count >= 2)
            #expect(line.start >= 0 && line.start < line.end && line.end <= 1)
            for point in line.points {
                #expect(point.x >= 0 && point.x <= size.width && point.y >= 0 && point.y <= size.height)
            }
        }
    }

    @Test("spreads outwards: side cracks and rings start after the main cracks")
    func spreads() {
        let lines = CrackPattern.make(origin: Self.origins[0], size: size, seed: 3)
        let others = lines.filter { $0.kind != .ray }
        #expect(!others.isEmpty)
        #expect(others.allSatisfy { $0.start > 0 })
        #expect(lines.map(\.end).max() == 1)
    }

    @Test("the same seed draws the same glass, another seed a different one")
    func seeded() {
        let origin = Self.origins[0]
        #expect(CrackPattern.make(origin: origin, size: size, seed: 5)
                == CrackPattern.make(origin: origin, size: size, seed: 5))
        #expect(CrackPattern.make(origin: origin, size: size, seed: 5)
                != CrackPattern.make(origin: origin, size: size, seed: 6))
    }

    @Test("an empty screen has nothing to crack, and a tap off screen is pulled back on")
    func edges() {
        #expect(CrackPattern.make(origin: .zero, size: .zero, seed: 1).isEmpty)
        let outside = CrackPattern.make(origin: CGPoint(x: -50, y: 5000), size: size, seed: 1)
        #expect(outside.first?.points.first == CGPoint(x: 0, y: size.height))
    }

    @Test("maps the finger on the trackpad to the same place on the screen")
    func maps() {
        #expect(CrackPattern.origin(x: 0, y: 1, in: size) == CGPoint(x: 0, y: size.height))
        #expect(CrackPattern.origin(x: 0.5, y: 0.5, in: size) == CGPoint(x: 756, y: 491))
        #expect(CrackPattern.origin(x: 1.4, y: -0.2, in: size) == CGPoint(x: size.width, y: 0))
    }
}

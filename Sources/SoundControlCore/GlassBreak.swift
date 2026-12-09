import CoreGraphics

/// One crack in the glass, thinning from `startWidth` at its first point to `endWidth` at its last.
public struct GlassCrack: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Bursts out of the impact.
        case ray
        /// A short chord between neighbouring rays; together they make the web.
        case ring
        /// A fine fork off a ray.
        case splinter
        /// A stretch of a ray where the broken edge catches the light.
        case glint
    }

    public let kind: Kind
    public let points: [CGPoint]
    public let startWidth: CGFloat
    public let endWidth: CGFloat
    /// 0...1, how strongly this edge catches the light.
    public let brightness: Double
}

/// A piece of glass that sits tilted: `tone` above zero reflects light, below zero falls into shade.
public struct GlassShard: Equatable, Sendable {
    public let points: [CGPoint]
    public let tone: Double
}

/// Everything one blow does to the screen.
public struct GlassBreak: Equatable, Sendable {
    /// Where it was hit, on screen.
    public let origin: CGPoint
    /// Distance from the impact to the farthest corner, so a circle this big covers the screen.
    public let reach: CGFloat
    public let cracks: [GlassCrack]
    public let shards: [GlassShard]
    /// Tiny pieces of crushed glass at the impact.
    public let crumbs: [GlassShard]
}

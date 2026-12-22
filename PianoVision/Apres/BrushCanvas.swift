import CoreGraphics
import RealityKit
import UIKit

/// The canvas bitmap. Strokes are drawn as a loaded brush: a body of paint plus a few thinner
/// bristle streaks a little lighter and darker, so they read as oil paint rather than vector lines.
@MainActor
final class BrushCanvas {
    let plan: PaintingPlan
    let scale: CGFloat
    let width: Int
    let height: Int
    private let context: CGContext
    private(set) var texture: TextureResource?
    private var dirty = true
    private var lastUpload: TimeInterval = 0
    /// Strokes being brushed on, each drawn a little further every frame.
    private var active: [ActiveStroke] = []
    private var clock: Double = 0

    private struct Bristle {
        var across, load, start, shade, warm, width, alpha: Float
    }

    private final class ActiveStroke {
        let stroke: PlannedStroke
        let spine: [SIMD2<Float>]
        let normals: [SIMD2<Float>]
        let bristles: [Bristle]
        let begin: Double
        let duration: Double
        var drawn = 0
        init(stroke: PlannedStroke, spine: [SIMD2<Float>], normals: [SIMD2<Float>], bristles: [Bristle], begin: Double, duration: Double) {
            self.stroke = stroke; self.spine = spine; self.normals = normals; self.bristles = bristles
            self.begin = begin; self.duration = duration
        }
    }

    /// On black, for the dark room: the paint reads as light.
    let dark: Bool

    init(plan: PaintingPlan, scale: CGFloat = 1.5, dark: Bool = false) {
        self.plan = plan
        self.dark = dark
        self.scale = scale
        width = Int(CGFloat(plan.size.x) * scale)
        height = Int(CGFloat(plan.size.y) * scale)
        context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Flip so plan coordinates (origin top-left) draw the right way up.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        clear()
        if let image = context.makeImage() {
            texture = try? TextureResource.generate(from: image, options: .init(semantic: .color))
        }
    }

    func clear() {
        active.removeAll()
        let g = dark ? SIMD3<Float>(0.015, 0.015, 0.02) : plan.ground
        context.setFillColor(red: CGFloat(g.x), green: CGFloat(g.y), blue: CGFloat(g.z), alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(plan.size.x), height: CGFloat(plan.size.y)))
        // Faint canvas weave.
        guard !dark else { dirty = true; return }
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<1400 {
            let y = CGFloat.random(in: 0...CGFloat(plan.size.y), using: &rng)
            let shade = CGFloat.random(in: -0.04...0.04, using: &rng)
            context.setStrokeColor(red: CGFloat(g.x) + shade, green: CGFloat(g.y) + shade, blue: CGFloat(g.z) + shade, alpha: 0.25)
            context.setLineWidth(0.6)
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: CGFloat(plan.size.x), y: y))
            context.strokePath()
        }
        dirty = true
    }

    /// Brush strokes on, one after another across `duration` seconds; each takes a moment to drag
    /// across the canvas rather than appearing whole.
    func paint(_ strokes: some Collection<PlannedStroke>, over duration: Double, brushTime: Double = 0.45) {
        let list = Array(strokes)
        guard !list.isEmpty else { return }
        for (i, stroke) in list.enumerated() {
            guard let prepared = prepare(stroke) else { continue }
            let length = zip(prepared.spine, prepared.spine.dropFirst()).reduce(Float(0)) { $0 + simd_distance($1.0, $1.1) }
            let time = brushTime * Double(min(max(length / 40, 0.6), 1.6))
            active.append(ActiveStroke(stroke: stroke, spine: prepared.spine, normals: prepared.normals, bristles: prepared.bristles,
                                       begin: clock + duration * Double(i) / Double(list.count), duration: time))
        }
    }

    /// Finish everything still being painted right away.
    func flush() {
        for stroke in active { advance(stroke, to: stroke.spine.count - 1) }
        active.removeAll()
        dirty = true
    }

    func update(deltaTime: Double, time: TimeInterval) {
        clock += deltaTime
        if !active.isEmpty {
            for stroke in active where clock > stroke.begin {
                let q = min((clock - stroke.begin) / stroke.duration, 1)
                // Ease out: the brush slows as it lifts.
                let eased = 1 - pow(1 - q, 2)
                advance(stroke, to: Int(eased * Double(stroke.spine.count - 1)))
            }
            active.removeAll { $0.drawn >= $0.spine.count - 1 }
            dirty = true
        }
        // Uploading the texture is the expensive part, so cap it at ~30 Hz.
        guard dirty, time - lastUpload > 0.033, let texture, let image = context.makeImage() else { return }
        try? texture.replace(withImage: image, options: .init(semantic: .color))
        dirty = false
        lastUpload = time
    }

    func makeImage() -> CGImage? { context.makeImage() }

    var isIdle: Bool { active.isEmpty }

    /// A real loaded brush rather than a felt-tip: a soft body of paint, then a fan of bristles
    /// that each carry their own shade and run dry at their own point. The brush lands narrow,
    /// spreads under pressure and lifts off in a dry, broken tail.
    private func pressure(_ t: Float) -> Float {
        let land = smooth(0, 0.18, t), lift = 1 - 0.55 * smooth(0.65, 1, t)
        return 0.35 + 0.65 * land * lift
    }

    private func prepare(_ stroke: PlannedStroke) -> (spine: [SIMD2<Float>], normals: [SIMD2<Float>], bristles: [Bristle])? {
        let spine = Self.spine(stroke.points)
        guard spine.count >= 2 else { return nil }
        let c = stroke.color
        let w = stroke.width
        var rng = SplitMix(seed: UInt64(bitPattern: Int64((c.x * 9_973 + c.y * 7_919 + spine[0].x * 31 + spine[0].y) * 1_000)))
        var normals = [SIMD2<Float>](repeating: [0, 1], count: spine.count)
        for i in spine.indices {
            let d = spine[min(i + 1, spine.count - 1)] - spine[max(i - 1, 0)]
            let len = simd_length(d)
            if len > 1e-4 { normals[i] = SIMD2(-d.y, d.x) / len }
        }
        let count = min(max(Int(w * 1.1), 5), 22)
        var bristles: [Bristle] = []
        for k in 0..<count {
            let across = (Float(k) + Float.random(in: 0.2...0.8, using: &rng)) / Float(count) - 0.5
            bristles.append(Bristle(
                across: across,
                // Each bristle runs out of paint somewhere in the last stretch; the edges go first.
                load: Float.random(in: 0.72...1.0, using: &rng) - abs(across) * 0.35,
                start: Float.random(in: 0...0.08, using: &rng),
                shade: Float.random(in: 0.82...1.16, using: &rng),
                warm: Float.random(in: -0.025...0.025, using: &rng),
                width: max(w / Float(count) * Float.random(in: 1.1...2.0, using: &rng), 0.7),
                alpha: stroke.alpha * Float.random(in: 0.55...0.9, using: &rng)))
        }
        return (spine, normals, bristles)
    }

    /// A real loaded brush rather than a felt-tip: a soft body of paint, then a fan of bristles
    /// that each carry their own shade and run dry at their own point. The brush lands narrow,
    /// spreads under pressure and lifts off in a dry, broken tail. Drawn up to sample `target`.
    private func advance(_ a: ActiveStroke, to target: Int) {
        let from = a.drawn
        guard target > from else { return }
        let n = a.spine.count
        let c = a.stroke.color
        let w = a.stroke.width
        func edge(_ i: Int, _ side: Float) -> CGPoint {
            let t = Float(i) / Float(n - 1)
            return cg(a.spine[i] + a.normals[i] * (side * w * 0.42 * pressure(t)))
        }
        // Body, as one piece for this stretch so it has no seams.
        let body = CGMutablePath()
        body.move(to: edge(from, 1))
        for i in (from + 1)...target { body.addLine(to: edge(i, 1)) }
        for i in stride(from: target, through: from, by: -1) { body.addLine(to: edge(i, -1)) }
        body.closeSubpath()
        context.setShouldAntialias(false)
        context.addPath(body)
        context.setFillColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(a.stroke.alpha) * 0.42)
        context.fillPath()
        context.setShouldAntialias(true)

        context.setLineCap(.butt)
        for (k, b) in a.bristles.enumerated() {
            let path = CGMutablePath()
            var started = false
            for i in from...target {
                let t = Float(i) / Float(n - 1)
                if t < b.start { continue }
                if t > b.load { break }
                let wobble = sin(t * 9 + Float(k)) * 0.04
                let p = cg(a.spine[i] + a.normals[i] * (w * (b.across + wobble) * pressure(t)))
                if started { path.addLine(to: p) } else { path.move(to: p); started = true }
            }
            guard started, !path.isEmpty else { continue }
            context.addPath(path)
            context.setLineWidth(CGFloat(b.width))
            context.setStrokeColor(red: CGFloat(min(c.x * b.shade + b.warm, 1)), green: CGFloat(min(c.y * b.shade, 1)),
                                   blue: CGFloat(min(c.z * b.shade - b.warm, 1)), alpha: CGFloat(b.alpha))
            context.strokePath()
        }
        context.setLineCap(.round)
        a.drawn = target
    }

    /// A smooth line through the stroke's control points, about one sample per pixel.
    private static func spine(_ points: [SIMD2<Float>]) -> [SIMD2<Float>] {
        guard let first = points.first else { return [] }
        if points.count == 1 { return [first - [1.5, 0], first + [1.5, 0]] }
        var out: [SIMD2<Float>] = []
        for i in 0..<(points.count - 1) {
            let p0 = points[max(i - 1, 0)], p1 = points[i], p2 = points[i + 1], p3 = points[min(i + 2, points.count - 1)]
            let steps = max(Int(simd_distance(p1, p2) / 1.5), 2)
            for j in 0..<steps {
                let t = Float(j) / Float(steps)
                let t2 = t * t, t3 = t2 * t
                var v = 2 * p1
                v += (p2 - p0) * t
                v += (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
                v += (3 * p1 - p0 - 3 * p2 + p3) * t3
                out.append(v * 0.5)
            }
        }
        out.append(points.last!)
        return out
    }

    private func cg(_ p: SIMD2<Float>) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }

    private func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// Small, fast, seedable: each stroke gets the same bristles every time it's drawn.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

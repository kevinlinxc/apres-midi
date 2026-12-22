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
    /// Strokes waiting to be laid down, a few per frame, so a landing brush visibly paints.
    private var queue: [PlannedStroke] = []
    private var queueRate: Double = 0
    private var queueBudget: Double = 0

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
        queue.removeAll()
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

    /// Queue strokes to be laid down over `duration` seconds.
    func paint(_ strokes: some Collection<PlannedStroke>, over duration: Double) {
        queue.append(contentsOf: strokes)
        queueRate = max(queueRate, Double(queue.count) / max(duration, 0.05))
    }

    /// Paint everything still queued right away.
    func flush() {
        for stroke in queue { draw(stroke) }
        queue.removeAll()
        dirty = true
    }

    func update(deltaTime: Double, time: TimeInterval) {
        if !queue.isEmpty {
            queueBudget += queueRate * deltaTime
            let count = min(queue.count, Int(queueBudget))
            if count > 0 {
                for stroke in queue.prefix(count) { draw(stroke) }
                queue.removeFirst(count)
                queueBudget -= Double(count)
                dirty = true
            }
            if queue.isEmpty { queueRate = 0; queueBudget = 0 }
        }
        // Uploading the texture is the expensive part, so cap it at ~20 Hz.
        guard dirty, time - lastUpload > 0.05, let texture, let image = context.makeImage() else { return }
        try? texture.replace(withImage: image, options: .init(semantic: .color))
        dirty = false
        lastUpload = time
    }

    func makeImage() -> CGImage? { context.makeImage() }

    var isIdle: Bool { queue.isEmpty }

    /// A real loaded brush rather than a felt-tip: a soft body of paint, then a fan of bristles
    /// that each carry their own shade and run dry at their own point. The brush lands narrow,
    /// spreads under pressure and lifts off in a dry, broken tail.
    private func draw(_ stroke: PlannedStroke) {
        let spine = Self.spine(stroke.points)
        guard spine.count >= 2 else { return }
        let c = stroke.color
        let w = Float(stroke.width)
        var rng = SplitMix(seed: UInt64(bitPattern: Int64((c.x * 9_973 + c.y * 7_919 + Float(spine[0].x) * 31 + Float(spine[0].y)) * 1_000)))

        // Normals along the spine.
        var normals = [SIMD2<Float>](repeating: [0, 1], count: spine.count)
        for i in spine.indices {
            let a = spine[max(i - 1, 0)], b = spine[min(i + 1, spine.count - 1)]
            let d = b - a
            let len = simd_length(d)
            if len > 1e-4 { normals[i] = SIMD2(-d.y, d.x) / len }
        }
        func pressure(_ t: Float) -> Float {
            let land = smooth(0, 0.18, t), lift = 1 - 0.55 * smooth(0.65, 1, t)
            return 0.35 + 0.65 * land * lift
        }
        let n = spine.count

        // Body: the stroke's shape filled thinly, so the bristles sit on paint rather than on air.
        let body = CGMutablePath()
        for i in 0..<n {
            let t = Float(i) / Float(n - 1)
            let p = spine[i] + normals[i] * (w * 0.42 * pressure(t))
            i == 0 ? body.move(to: cg(p)) : body.addLine(to: cg(p))
        }
        for i in stride(from: n - 1, through: 0, by: -1) {
            let t = Float(i) / Float(n - 1)
            body.addLine(to: cg(spine[i] - normals[i] * (w * 0.42 * pressure(t))))
        }
        body.closeSubpath()
        context.addPath(body)
        context.setFillColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(stroke.alpha) * 0.42)
        context.fillPath()

        // Bristles.
        let count = min(max(Int(w * 1.1), 5), 22)
        context.setLineCap(.butt)
        for k in 0..<count {
            let across = (Float(k) + Float.random(in: 0.2...0.8, using: &rng)) / Float(count) - 0.5
            // Each bristle runs out of paint somewhere in the last stretch; the edges go first.
            let load = Float.random(in: 0.72...1.0, using: &rng) - abs(across) * 0.35
            let start = Float.random(in: 0...0.08, using: &rng)
            let shade = Float.random(in: 0.82...1.16, using: &rng)
            let warm = Float.random(in: -0.025...0.025, using: &rng)
            let path = CGMutablePath()
            var started = false
            for i in 0..<n {
                let t = Float(i) / Float(n - 1)
                if t < start { continue }
                if t > load { break }
                let wobble = sin(t * 9 + Float(k)) * 0.04
                let p = spine[i] + normals[i] * (w * (across + wobble) * pressure(t))
                if started { path.addLine(to: cg(p)) } else { path.move(to: cg(p)); started = true }
            }
            guard started else { continue }
            context.addPath(path)
            context.setLineWidth(CGFloat(max(w / Float(count) * Float.random(in: 1.1...2.0, using: &rng), 0.7)))
            context.setStrokeColor(red: CGFloat(min(c.x * shade + warm, 1)), green: CGFloat(min(c.y * shade, 1)),
                                   blue: CGFloat(min(c.z * shade - warm, 1)),
                                   alpha: CGFloat(stroke.alpha * Float.random(in: 0.55...0.9, using: &rng)))
            context.strokePath()
        }
        context.setLineCap(.round)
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

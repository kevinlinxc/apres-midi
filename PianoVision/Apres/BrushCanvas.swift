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

    private func draw(_ stroke: PlannedStroke) {
        guard let first = stroke.points.first else { return }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: CGFloat(first.x), y: CGFloat(first.y)))
        if stroke.points.count == 1 {
            path.addLine(to: CGPoint(x: CGFloat(first.x) + 0.5, y: CGFloat(first.y)))
        } else {
            // Smooth the polyline through midpoints.
            for i in 1..<stroke.points.count {
                let p = stroke.points[i - 1], q = stroke.points[i]
                let mid = (p + q) / 2
                path.addQuadCurve(to: CGPoint(x: CGFloat(mid.x), y: CGFloat(mid.y)), control: CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
            }
            let last = stroke.points.last!
            path.addLine(to: CGPoint(x: CGFloat(last.x), y: CGFloat(last.y)))
        }
        let c = stroke.color
        let w = CGFloat(stroke.width)
        context.addPath(path)
        context.setLineWidth(w)
        context.setStrokeColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(stroke.alpha))
        context.strokePath()

        // Bristle streaks along the stroke.
        guard w > 5 else { return }
        let offsets: [(CGFloat, CGFloat)] = [(-0.3, 1.08), (0.05, 0.92), (0.3, 1.1)]
        let dir = stroke.points.count > 1 ? normalize(stroke.points.last! - first + SIMD2(0.0001, 0)) : SIMD2<Float>(1, 0)
        let normal = CGPoint(x: CGFloat(-dir.y), y: CGFloat(dir.x))
        for (offset, shade) in offsets {
            context.saveGState()
            context.translateBy(x: normal.x * offset * w, y: normal.y * offset * w)
            context.addPath(path)
            context.setLineWidth(max(w * 0.12, 0.8))
            context.setStrokeColor(red: min(CGFloat(c.x) * shade, 1), green: min(CGFloat(c.y) * shade, 1),
                                   blue: min(CGFloat(c.z) * shade, 1), alpha: 0.35)
            context.strokePath()
            context.restoreGState()
        }
    }
}

import CoreGraphics
import UIKit

/// Paints a landscape onto a bitmap one brush dab at a time. Each note queues a "stroke" (a list
/// of dabs); `step()` draws a few dabs per frame so you can watch the scene paint itself.
///
/// Register decides what gets painted:
/// - Bass (A0–B2): raises rolling hills in a height map, then paints the new ridge and its body.
/// - Middle white keys (C3–B4): trees growing out of the hills. Black keys: flowers.
/// - Treble (C5 and up): clouds when soft; birds (day) or stars (night) when loud.
/// - Chords (3+ notes together): a wash of colour across the sky, hue from the chord's root.
/// - Sustain pedal: wet brush, bigger and more transparent dabs.
/// - Time of day drifts from morning to night as you play more notes.
final class CanvasPainter {
    struct Dab {
        var center: CGPoint
        var radius: CGFloat
        var color: UIColor
    }

    let width: Int
    let height: Int
    private let context: CGContext
    private var pending: [Dab] = []
    private var terrain: [CGFloat]
    private(set) var notesPainted = 0
    var wetBrush = false
    var dabsPerStep = 140

    var isIdle: Bool { pending.isEmpty }
    /// 0 = morning, 1 = deep night.
    var timeOfDay: CGFloat { min(CGFloat(notesPainted) / 700, 1) }

    init(width: Int = 1024, height: Int = 512) {
        self.width = width
        self.height = height
        context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        terrain = Array(repeating: CGFloat(height) * 0.1, count: 128)
        clear()
    }

    func clear() {
        pending.removeAll()
        notesPainted = 0
        terrain = Array(repeating: CGFloat(height) * 0.1, count: terrain.count)
        // Warm paper with a faint gradient.
        let paper = UIColor(red: 0.96, green: 0.94, blue: 0.88, alpha: 1)
        context.setFillColor(paper.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for i in 0..<60 {
            let y = CGFloat(i) / 60 * CGFloat(height)
            context.setFillColor(UIColor(white: 0.5, alpha: 0.004 * CGFloat(i % 3)).cgColor)
            context.fill(CGRect(x: 0, y: y, width: CGFloat(width), height: CGFloat(height) / 60))
        }
    }

    func makeImage() -> CGImage? { context.makeImage() }

    /// Draws up to `dabsPerStep` queued dabs. Returns true if anything changed.
    @discardableResult
    func step() -> Bool {
        guard !pending.isEmpty else { return false }
        let count = min(dabsPerStep, pending.count)
        for dab in pending.prefix(count) { draw(dab) }
        pending.removeFirst(count)
        return true
    }

    // MARK: Musical input

    func paint(note: UInt8, velocity: UInt8) {
        notesPainted += 1
        let v = CGFloat(velocity) / 127
        switch note {
        case ..<48:
            paintHill(x: x(for: note, range: 21...47), strength: v, note: note)
        case 48..<72:
            let x = x(for: note, range: 48...71)
            if KeyboardGeometry.isBlack(note) {
                paintFlower(x: x, strength: v, note: note)
            } else {
                paintTree(x: x, strength: v, note: note)
            }
        default:
            let x = x(for: note, range: 72...108)
            let y = CGFloat(height) * (0.62 + 0.33 * CGFloat(Int(note) - 72) / 36) + jitter(12)
            if v > 0.62 {
                timeOfDay > 0.6 ? paintStar(x: x, y: y, strength: v) : paintBird(x: x, y: y, strength: v)
            } else {
                paintCloud(x: x, y: y, strength: v)
            }
        }
    }

    func paintChord(root: UInt8, size: Int) {
        let hue = CGFloat((Int(root) * 7) % 12) / 12
        let dusk = timeOfDay
        // Blend the chord's colour with the current sky colour.
        let sky = UIColor(hue: 0.58 - 0.08 * dusk, saturation: 0.35 + 0.2 * dusk, brightness: 0.95 - 0.6 * dusk, alpha: 1)
        let tint = UIColor(hue: hue, saturation: 0.45, brightness: 0.95 - 0.4 * dusk, alpha: 1)
        let color = blend(sky, tint, 0.45)
        let baseY = CGFloat(height) * 0.5
        var x: CGFloat = -20
        var row = 0
        let alpha = 0.035 + 0.01 * CGFloat(min(size, 6))
        while x < CGFloat(width) + 40 {
            for r in 0..<6 {
                let y = baseY + CGFloat(r) * CGFloat(height) * 0.09 + jitter(10)
                queue(CGPoint(x: x + jitter(8), y: y), 46 + jitter(8), color.withAlphaComponent(alpha))
            }
            x += 34
            row += 1
        }
    }

    // MARK: Motifs

    private func paintHill(x: CGFloat, strength v: CGFloat, note: UInt8) {
        let radius = 70 + 140 * v
        let amplitude = 10 + 45 * v
        let columnWidth = CGFloat(width) / CGFloat(terrain.count - 1)
        for index in terrain.indices {
            let dx = (CGFloat(index) * columnWidth - x) / radius
            terrain[index] = min(terrain[index] + amplitude * exp(-dx * dx * 2.5), CGFloat(height) * 0.55)
        }
        let nearness = min(CGFloat(notesPainted) / 400, 1)
        let hue = 0.24 + 0.1 * CGFloat(Int(note) % 7) / 7
        let body = UIColor(hue: hue, saturation: 0.45 + 0.15 * nearness, brightness: 0.62 - 0.25 * nearness - 0.25 * timeOfDay, alpha: 1)
        let ridge = UIColor(hue: hue, saturation: 0.55, brightness: 0.45 - 0.2 * timeOfDay, alpha: 1)
        // Body: sweep left to right, top to bottom.
        var px = x - radius
        while px <= x + radius {
            let top = ground(at: px)
            var py = top - 6
            while py > 0 {
                queue(CGPoint(x: px + jitter(3), y: py), 11 + jitter(3), body.withAlphaComponent(0.28))
                py -= 13
            }
            px += 9
        }
        px = x - radius
        while px <= x + radius {
            queue(CGPoint(x: px, y: ground(at: px)), 4 + 3 * v, ridge.withAlphaComponent(0.55))
            px += 4
        }
    }

    private func paintTree(x: CGFloat, strength v: CGFloat, note: UInt8) {
        let base = ground(at: x) - 4
        let trunkHeight = 30 + 90 * v
        let trunk = UIColor(hue: 0.07, saturation: 0.55, brightness: 0.35 - 0.15 * timeOfDay, alpha: 0.85)
        var y = base
        let lean = jitter(10)
        while y < base + trunkHeight {
            let t = (y - base) / trunkHeight
            queue(CGPoint(x: x + lean * t, y: y), 4.5 - 2 * t + 2 * v, trunk)
            y += 3
        }
        let crown = CGPoint(x: x + lean, y: base + trunkHeight)
        let crownRadius = 14 + 30 * v
        let hue = 0.22 + 0.16 * (0.5 + 0.5 * sin(CGFloat(note)))
        for i in 0..<Int(18 + 22 * v) {
            let angle = CGFloat.random(in: 0...(2 * .pi))
            let distance = CGFloat.random(in: 0...crownRadius) * (i < 6 ? 0.4 : 1)
            let leaf = UIColor(hue: hue + jitter(0.03), saturation: 0.55 + jitter(0.1),
                               brightness: 0.55 + jitter(0.12) - 0.3 * timeOfDay, alpha: 0.5)
            queue(CGPoint(x: crown.x + cos(angle) * distance, y: crown.y + sin(angle) * distance * 0.8),
                  5 + 6 * v + jitter(2), leaf)
        }
    }

    private func paintFlower(x: CGFloat, strength v: CGFloat, note: UInt8) {
        let base = ground(at: x) - 3
        let stemHeight = 10 + 22 * v
        var y = base
        while y < base + stemHeight {
            queue(CGPoint(x: x, y: y), 1.6, UIColor(hue: 0.3, saturation: 0.6, brightness: 0.45, alpha: 0.9))
            y += 2
        }
        let head = CGPoint(x: x, y: base + stemHeight)
        let petal = Palette.pitchClass(note, saturation: 0.75, brightness: 0.95 - 0.3 * timeOfDay)
        let petalRadius = 3 + 4 * v
        for i in 0..<5 {
            let angle = CGFloat(i) / 5 * 2 * .pi
            queue(CGPoint(x: head.x + cos(angle) * petalRadius, y: head.y + sin(angle) * petalRadius),
                  petalRadius * 0.8, petal.withAlphaComponent(0.85))
        }
        queue(head, petalRadius * 0.5, UIColor(hue: 0.13, saturation: 0.9, brightness: 0.95, alpha: 1))
    }

    private func paintCloud(x: CGFloat, y: CGFloat, strength v: CGFloat) {
        let tint = UIColor(white: 1 - 0.45 * timeOfDay, alpha: 1)
        for _ in 0..<Int(8 + 10 * v) {
            queue(CGPoint(x: x + jitter(40 + 30 * v), y: y + jitter(8)), 12 + jitter(5) + 12 * v,
                  tint.withAlphaComponent(0.22))
        }
    }

    private func paintBird(x: CGFloat, y: CGFloat, strength v: CGFloat) {
        let span = 8 + 10 * v
        let ink = UIColor(white: 0.15, alpha: 0.8)
        for i in 0...8 {
            let t = CGFloat(i) / 8
            let dy = sin(t * .pi) * span * 0.35
            queue(CGPoint(x: x - span + t * span, y: y + dy), 1.4, ink)
            queue(CGPoint(x: x + t * span, y: y + sin((1 - t) * .pi) * span * 0.35), 1.4, ink)
        }
    }

    private func paintStar(x: CGFloat, y: CGFloat, strength v: CGFloat) {
        queue(CGPoint(x: x, y: y), 9 + 8 * v, UIColor(hue: 0.14, saturation: 0.3, brightness: 1, alpha: 0.12))
        queue(CGPoint(x: x, y: y), 2 + 2 * v, UIColor(hue: 0.14, saturation: 0.15, brightness: 1, alpha: 0.95))
    }

    // MARK: Helpers

    private func x(for note: UInt8, range: ClosedRange<Int>) -> CGFloat {
        let t = CGFloat(Int(note) - range.lowerBound) / CGFloat(range.upperBound - range.lowerBound)
        return 30 + max(0, min(1, t)) * CGFloat(width - 60) + jitter(14)
    }

    private func ground(at x: CGFloat) -> CGFloat {
        let position = max(0, min(CGFloat(terrain.count - 1), x / CGFloat(width) * CGFloat(terrain.count - 1)))
        let lower = Int(position)
        let upper = min(lower + 1, terrain.count - 1)
        let t = position - CGFloat(lower)
        return terrain[lower] * (1 - t) + terrain[upper] * t
    }

    private func queue(_ center: CGPoint, _ radius: CGFloat, _ color: UIColor) {
        var dab = Dab(center: center, radius: max(radius, 0.8), color: color)
        if wetBrush {
            dab.radius *= 1.5
            dab.color = color.withAlphaComponent(color.cgColor.alpha * 0.6)
        }
        pending.append(dab)
    }

    private func draw(_ dab: Dab) {
        context.setFillColor(dab.color.cgColor)
        // Slightly squashed ellipses read as brush marks rather than dots.
        context.fillEllipse(in: CGRect(x: dab.center.x - dab.radius, y: dab.center.y - dab.radius * 0.8,
                                       width: dab.radius * 2, height: dab.radius * 1.6))
    }

    private func jitter(_ amount: CGFloat) -> CGFloat { CGFloat.random(in: -amount...amount) }

    private func blend(_ a: UIColor, _ b: UIColor, _ t: CGFloat) -> UIColor {
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, alpha: 1)
    }
}

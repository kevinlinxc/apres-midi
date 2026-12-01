import RealityKit
import SwiftUI

/// A canvas floating behind the keyboard that paints a landscape, stroke by stroke, as you play.
/// See `CanvasPainter` for how notes map to hills, trees, flowers, sky and stars.
@MainActor
final class PaintedSceneMode: VisualMode {
    static let id = "painting"
    static let displayName = "Painted Scene"
    static let systemImage = "paintbrush.pointed.fill"
    static let summary = "A landscape paints itself as you play: bass builds hills, middle notes grow trees, high notes fill the sky."

    let root = Entity()
    let painter = CanvasPainter()
    private let context: ModeContext
    private let canvas = ModelEntity()
    private let frame = ModelEntity()
    private var texture: TextureResource?
    private var dirty = true
    private var lastUpload: TimeInterval = 0
    private var recentNotes: [(note: UInt8, time: TimeInterval)] = []
    private var lastChordTime: TimeInterval = 0
    private var layoutWidth: Float = 0
    let stats = Stats()

    @Observable final class Stats {
        var notesPainted = 0
        var timeOfDay: Double = 0
    }

    init(context: ModeContext) {
        self.context = context
        root.addChild(frame)
        root.addChild(canvas)
        if let image = painter.makeImage(),
           let texture = try? TextureResource.generate(from: image, options: .init(semantic: .color)) {
            self.texture = texture
            var material = UnlitMaterial()
            material.color = .init(tint: .white, texture: .init(texture))
            canvas.model = ModelComponent(mesh: .generatePlane(width: 1, height: 0.5), materials: [material])
        }
        frame.model = ModelComponent(mesh: .generateBox(width: 1.03, height: 0.53, depth: 0.01),
                                     materials: [UnlitMaterial(color: UIColor(white: 0.12, alpha: 1))])
        layout()
    }

    func noteOn(_ note: UInt8, velocity: UInt8, at time: TimeInterval) {
        painter.paint(note: note, velocity: velocity)
        stats.notesPainted = painter.notesPainted
        stats.timeOfDay = Double(painter.timeOfDay)

        recentNotes.append((note, time))
        recentNotes.removeAll { time - $0.time > 0.08 }
        if recentNotes.count >= 3, time - lastChordTime > 0.3 {
            lastChordTime = time
            painter.paintChord(root: recentNotes.map(\.note).min()!, size: recentNotes.count)
        }
    }

    func noteOff(_ note: UInt8, at time: TimeInterval) {}

    func sustainChanged(isDown: Bool, at time: TimeInterval) {
        painter.wetBrush = isDown
    }

    func update(deltaTime: Float, time: TimeInterval) {
        if layoutWidth != context.geometry.length { layout() }
        if painter.step() { dirty = true }
        // Re-uploading the texture is the expensive part, so cap it at ~30 Hz.
        guard dirty, time - lastUpload > 1.0 / 30, let texture, let image = painter.makeImage() else { return }
        try? texture.replace(withImage: image, options: .init(semantic: .color))
        dirty = false
        lastUpload = time
    }

    func reset() {
        painter.clear()
        stats.notesPainted = 0
        stats.timeOfDay = 0
        dirty = true
    }

    private func layout() {
        let geometry = context.geometry
        layoutWidth = geometry.length
        let width = geometry.length
        let height = width * Float(painter.height) / Float(painter.width)
        // Stand the canvas up behind the keys, like a giant music rest, tilted back a little.
        root.position = [geometry.centerX, 0.12 + height / 2, -geometry.whiteKeyDepth - 0.15]
        root.orientation = simd_quatf(angle: -.pi / 18, axis: [1, 0, 0])
        canvas.scale = [width, width, 1]
        frame.scale = [width, width, 1]
        frame.position = [0, 0, -0.006]
    }

    func makeControls() -> AnyView { AnyView(PaintingControls(mode: self, stats: stats)) }
}

private struct PaintingControls: View {
    let mode: PaintedSceneMode
    var stats: PaintedSceneMode.Stats
    @State private var snapshot: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(stats.notesPainted) strokes · \(timeLabel)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Text("Bass builds hills, middle white keys grow trees, black keys plant flowers, high notes add clouds, birds and stars. Chords wash the sky; hold sustain for a wet brush.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Button("New canvas", systemImage: "square.dashed") { mode.reset() }
                Button("Capture", systemImage: "camera") {
                    snapshot = mode.painter.makeImage().map { UIImage(cgImage: $0) }
                }
                if let snapshot {
                    ShareLink(item: Image(uiImage: snapshot),
                              preview: SharePreview("Piano painting", image: Image(uiImage: snapshot)))
                }
            }
        }
    }

    private var timeLabel: String {
        switch stats.timeOfDay {
        case ..<0.3: return "morning"
        case ..<0.6: return "afternoon"
        case ..<0.8: return "dusk"
        default: return "night"
        }
    }
}

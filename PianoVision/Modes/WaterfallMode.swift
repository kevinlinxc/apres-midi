import RealityKit
import SwiftUI

/// Piano-roll bars that grow up out of each key while it's held, then float away.
/// Colour = velocity. With the sustain pedal down, released notes keep growing until the pedal lifts.
@MainActor
final class WaterfallMode: VisualMode {
    static let id = "waterfall"
    static let displayName = "Rising Waterfall"
    static let systemImage = "chart.bar.fill"
    static let summary = "Bars rise from each key while you hold it. Colour shows how hard you played."

    let root = Entity()
    private let context: ModeContext
    private let materials = MaterialCache()
    private let unitBox = MeshResource.generateBox(size: 1)
    private var sustain = SustainTracker()
    private var bars: [Bar] = []
    private var active: [UInt8: Bar] = [:]

    // Tunables, exposed in the controls panel.
    private var settings = Settings()

    @Observable final class Settings {
        var speed: Float = 0.18       // m/s
        var maxHeight: Float = 1.2    // m above the keys before bars vanish
        var glow = true
    }

    private final class Bar {
        let note: UInt8
        let entity: ModelEntity
        let glow: ModelEntity?
        let start: TimeInterval
        var end: TimeInterval?
        init(note: UInt8, entity: ModelEntity, glow: ModelEntity?, start: TimeInterval) {
            self.note = note; self.entity = entity; self.glow = glow; self.start = start
        }
    }

    init(context: ModeContext) {
        self.context = context
    }

    func noteOn(_ note: UInt8, velocity: UInt8, at time: TimeInterval) {
        sustain.noteOn(note)
        release(note, at: time)   // re-striking a sustained note ends its previous bar
        let color = Palette.velocity(velocity)
        let entity = ModelEntity(mesh: unitBox, materials: [materials.unlit(color, opacity: 0.9)])
        var glow: ModelEntity?
        if settings.glow {
            let halo = ModelEntity(mesh: unitBox, materials: [materials.unlit(color, opacity: 0.18)])
            entity.addChild(halo)
            halo.scale = [2.2, 1.0, 1.6]
            glow = halo
        }
        root.addChild(entity)
        let bar = Bar(note: note, entity: entity, glow: glow, start: time)
        bars.append(bar)
        active[note] = bar
        position(bar, now: time)
    }

    func noteOff(_ note: UInt8, at time: TimeInterval) {
        if sustain.noteOff(note) { release(note, at: time) }
    }

    func sustainChanged(isDown: Bool, at time: TimeInterval) {
        for note in sustain.setPedal(isDown) { release(note, at: time) }
    }

    private func release(_ note: UInt8, at time: TimeInterval) {
        guard let bar = active.removeValue(forKey: note) else { return }
        bar.end = time
    }

    func update(deltaTime: Float, time: TimeInterval) {
        bars.removeAll { bar in
            let bottom = bar.end.map { Float(time - $0) * settings.speed } ?? 0
            if bottom > settings.maxHeight {
                bar.entity.removeFromParent()
                return true
            }
            position(bar, now: time)
            return false
        }
    }

    private func position(_ bar: Bar, now: TimeInterval) {
        let geometry = context.geometry
        let top = min(Float(now - bar.start) * settings.speed, settings.maxHeight + 0.5)
        let bottom = bar.end.map { Float(now - $0) * settings.speed } ?? 0
        let height = max(top - bottom, 0.003)
        let width = geometry.keyWidth(bar.note) * 0.8
        // Rise from the back of the keys so hands don't hide the bars.
        let z = -geometry.whiteKeyDepth + 0.01
        bar.entity.position = [geometry.x(bar.note), geometry.surfaceY(bar.note) + 0.015 + bottom + height / 2, z]
        bar.entity.scale = [width, height, width * 0.6]
        // Fade out near the top.
        let fade = 1 - max(0, (bottom + height - settings.maxHeight * 0.75) / (settings.maxHeight * 0.25))
        bar.entity.components.set(OpacityComponent(opacity: max(0, min(1, fade))))
    }

    func reset() {
        bars.forEach { $0.entity.removeFromParent() }
        bars.removeAll()
        active.removeAll()
    }

    func makeControls() -> AnyView {
        AnyView(WaterfallControls(settings: settings))
    }
}

private struct WaterfallControls: View {
    @Bindable var settings: WaterfallMode.Settings

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent("Rise speed") {
                Slider(value: $settings.speed, in: 0.05...0.5)
            }
            LabeledContent("Height") {
                Slider(value: $settings.maxHeight, in: 0.3...2.5)
            }
            Toggle("Glow halo", isOn: $settings.glow)
        }
    }
}

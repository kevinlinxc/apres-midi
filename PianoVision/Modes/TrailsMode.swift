import RealityKit
import SwiftUI

/// Each note launches a glowing orb that drifts upward, leaving a ribbon of particles behind it.
/// Holding the sustain pedal stretches the trails (particles live much longer).
@MainActor
final class TrailsMode: VisualMode {
    static let id = "trails"
    static let displayName = "Glow Trails"
    static let systemImage = "sparkles"
    static let summary = "Glowing orbs rise from the keys and leave particle ribbons. Sustain stretches the trails."

    let root = Entity()
    private let context: ModeContext
    private let materials = MaterialCache()
    private let orbMesh = MeshResource.generateSphere(radius: 1)
    private var sustain = SustainTracker()
    private var orbs: [Orb] = []
    private var active: [UInt8: Orb] = [:]
    private let settings = Settings()

    @Observable final class Settings {
        var trailLength: Float = 1.2       // seconds, pedal up
        var sustainedTrailLength: Float = 4.5
        var riseSpeed: Float = 0.12
        var wobble: Float = 0.03
    }

    private final class Orb {
        let note: UInt8
        let entity: ModelEntity
        let velocity: Float
        let start: TimeInterval
        var end: TimeInterval?
        var height: Float = 0
        let phase = Float.random(in: 0...(2 * .pi))
        init(note: UInt8, entity: ModelEntity, velocity: Float, start: TimeInterval) {
            self.note = note; self.entity = entity; self.velocity = velocity; self.start = start
        }
    }

    init(context: ModeContext) {
        self.context = context
    }

    private var lifeSpan: Double { Double(sustain.isDown ? settings.sustainedTrailLength : settings.trailLength) }

    func noteOn(_ note: UInt8, velocity: UInt8, at time: TimeInterval) {
        sustain.noteOn(note)
        release(note, at: time)
        let v = Float(velocity) / 127
        let color = Palette.velocity(velocity)
        let orb = ModelEntity(mesh: orbMesh, materials: [materials.unlit(color)])
        orb.scale = .init(repeating: 0.004 + 0.008 * v)

        var emitter = ParticleEmitterComponent()
        emitter.emitterShape = .sphere
        emitter.emitterShapeSize = [0.004, 0.004, 0.004]
        emitter.birthDirection = .normal
        emitter.speed = 0.01
        emitter.particlesInheritTransform = false     // particles stay where they were born -> trail
        emitter.mainEmitter.birthRate = 120 + 400 * v
        emitter.mainEmitter.lifeSpan = lifeSpan
        emitter.mainEmitter.lifeSpanVariation = 0.3
        emitter.mainEmitter.size = 0.002 + 0.003 * v
        emitter.mainEmitter.sizeMultiplierAtEndOfLifespan = 0.2
        emitter.mainEmitter.color = .evolving(start: .single(color), end: .single(Palette.pitchClass(note, saturation: 0.5)))
        emitter.mainEmitter.blendMode = .additive
        emitter.mainEmitter.opacityCurve = .linearFadeOut
        emitter.mainEmitter.noiseStrength = 0.02
        emitter.mainEmitter.noiseScale = 1
        emitter.mainEmitter.noiseAnimationSpeed = 0.5
        emitter.isEmitting = true

        // The emitter sits on a carrier entity so the orb's scale doesn't shrink the particles.
        let carrier = ModelEntity()
        carrier.components.set(emitter)
        carrier.addChild(orb)
        root.addChild(carrier)

        let entry = Orb(note: note, entity: carrier, velocity: v, start: time)
        orbs.append(entry)
        active[note] = entry
        place(entry, time: time)
    }

    func noteOff(_ note: UInt8, at time: TimeInterval) {
        if sustain.noteOff(note) { release(note, at: time) }
    }

    func sustainChanged(isDown: Bool, at time: TimeInterval) {
        for note in sustain.setPedal(isDown) { release(note, at: time) }
        // Stretch (or shorten) the trails of everything still emitting.
        for orb in orbs where orb.end == nil {
            guard var emitter = orb.entity.components[ParticleEmitterComponent.self] else { continue }
            emitter.mainEmitter.lifeSpan = lifeSpan
            orb.entity.components.set(emitter)
        }
    }

    private func release(_ note: UInt8, at time: TimeInterval) {
        guard let orb = active.removeValue(forKey: note) else { return }
        orb.end = time
        if var emitter = orb.entity.components[ParticleEmitterComponent.self] {
            emitter.isEmitting = false
            orb.entity.components.set(emitter)
        }
        orb.entity.children.first?.isEnabled = false
    }

    func update(deltaTime: Float, time: TimeInterval) {
        let maxLife = Double(settings.sustainedTrailLength) + 0.5
        orbs.removeAll { orb in
            if let end = orb.end, time - end > maxLife {
                orb.entity.removeFromParent()
                return true
            }
            if orb.end == nil {
                orb.height += deltaTime * settings.riseSpeed * (0.5 + orb.velocity)
            }
            place(orb, time: time)
            return false
        }
        // Keep things bounded if someone mashes the keyboard.
        while orbs.count > 160, let oldest = orbs.first {
            oldest.entity.removeFromParent()
            orbs.removeFirst()
        }
    }

    private func place(_ orb: Orb, time: TimeInterval) {
        let geometry = context.geometry
        let t = Float(time - orb.start)
        let sway = sin(t * 2.2 + orb.phase) * settings.wobble * min(orb.height * 4, 1)
        orb.entity.position = [geometry.x(orb.note) + sway,
                               geometry.surfaceY(orb.note) + 0.02 + orb.height,
                               -geometry.whiteKeyDepth + 0.02 + cos(t * 1.7 + orb.phase) * settings.wobble * 0.5]
    }

    func reset() {
        orbs.forEach { $0.entity.removeFromParent() }
        orbs.removeAll()
        active.removeAll()
    }

    func makeControls() -> AnyView { AnyView(TrailsControls(settings: settings)) }
}

private struct TrailsControls: View {
    @Bindable var settings: TrailsMode.Settings

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent("Trail length") { Slider(value: $settings.trailLength, in: 0.3...3) }
            LabeledContent("With sustain") { Slider(value: $settings.sustainedTrailLength, in: 1...10) }
            LabeledContent("Rise speed") { Slider(value: $settings.riseSpeed, in: 0.02...0.4) }
            LabeledContent("Wobble") { Slider(value: $settings.wobble, in: 0...0.1) }
        }
    }
}

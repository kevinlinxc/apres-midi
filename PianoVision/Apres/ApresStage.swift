import QuartzCore
import RealityKit
import SwiftUI

/// Everything that happens once you press Play: the canvas on its easel, notes rising off the keys,
/// brush strokes flying to the painting, and the song waiting for you to play each chord.
@MainActor
@Observable
final class ApresStage {
    enum Phase: Equatable { case idle, loading, playing, finished }

    // MARK: Choices from the home screen

    var painting: ApresPainting = ApresPainting.all[0]
    var song: ApresSong = ApresSong.all[1]
    var showSheetMusic = true

    // MARK: Progress

    private(set) var phase: Phase = .idle
    private(set) var score: Score?
    private(set) var stepIndex = 0
    /// Notes whose strokes are on the canvas.
    private(set) var notesPlayed = 0
    private(set) var loadError: String?
    var totalNotes: Int { score?.notes.count ?? 0 }
    var currentStep: ScoreStep? {
        guard let score, stepIndex < score.steps.count else { return nil }
        return score.steps[stepIndex]
    }

    // MARK: Scene

    /// World space.
    @ObservationIgnored let root = Entity()
    @ObservationIgnored let canvasRoot = Entity()
    /// Holds the sheet music panel; follows your head.
    @ObservationIgnored let sheetHolder = Entity()
    @ObservationIgnored weak var keyboardEntity: Entity?
    @ObservationIgnored var geometry = KeyboardGeometry()
    @ObservationIgnored var devicePose: () -> simd_float4x4? = { nil }

    @ObservationIgnored private let headAnchor = AnchorEntity(.head, trackingMode: .continuous)
    @ObservationIgnored private let canvasPlane = ModelEntity()
    @ObservationIgnored private let revealPlane = ModelEntity()
    @ObservationIgnored private let frame = Entity()
    @ObservationIgnored private var canvas: BrushCanvas?
    @ObservationIgnored private var plan: PaintingPlan?
    @ObservationIgnored private var assignments: [StrokeAssignment] = []
    @ObservationIgnored private var follower: ScoreFollower?
    @ObservationIgnored private var painted: Set<Int> = []
    @ObservationIgnored private var canvasSize: SIMD2<Float> = [1.2, 0.9]
    @ObservationIgnored private var canvasPlaced = false
    @ObservationIgnored private var rising: [UInt8: RisingNote] = [:]
    @ObservationIgnored private var fading: [RisingNote] = []
    @ObservationIgnored private var flights: [Flight] = []
    @ObservationIgnored private var transients: [(entity: Entity, until: TimeInterval)] = []
    @ObservationIgnored private var finaleStarted = false
    @ObservationIgnored private var revealStart: TimeInterval?
    @ObservationIgnored private var now: TimeInterval = 0
    @ObservationIgnored private var paletteColours: [UIColor] = []
    @ObservationIgnored private let unitBox = MeshResource.generateBox(size: 1)
    @ObservationIgnored private let unitPlane = MeshResource.generatePlane(width: 1, height: 1)
    @ObservationIgnored private let brushTexture = ApresStage.makeBrushTexture()
    /// The black room: the real room is hidden and a lit piano stands in for the real one.
    var darkRoom = false { didSet { dark.isEnabled = darkRoom } }
    @ObservationIgnored let dark = DarkRoom()
    @ObservationIgnored private var dragStart: (entity: SIMD3<Float>, hand: SIMD3<Float>)?

    static let canvasWidth: Float = 1.2

    /// A column of light growing out of a held key.
    private final class RisingNote {
        let note: UInt8
        let scoreIndex: Int?      // nil for a wrong note
        let colour: UIColor
        let entity = Entity()     // sits on the key top, unscaled
        let core: ModelEntity
        let halo: ModelEntity
        let plate: ModelEntity
        var sparks: Entity?
        var height: Float = 0.008
        var lift: Float = 0
        var age: Float = 0
        init(note: UInt8, scoreIndex: Int?, colour: UIColor, core: ModelEntity, halo: ModelEntity, plate: ModelEntity) {
            self.note = note; self.scoreIndex = scoreIndex; self.colour = colour
            self.core = core; self.halo = halo; self.plate = plate
        }
    }

    private final class Flight {
        let scoreIndex: Int
        let paints: Bool
        let colour: UIColor
        let container: Entity
        let pillar: Entity
        let brush: ModelEntity
        let glow: ModelEntity
        let trail: Entity
        let from: SIMD3<Float>
        let fromRotation: simd_quatf
        let duration: Float
        let lift: Float
        var t: Float = 0
        var landed = false
        init(scoreIndex: Int, paints: Bool, colour: UIColor, container: Entity, pillar: Entity, brush: ModelEntity,
             glow: ModelEntity, trail: Entity, from: SIMD3<Float>, fromRotation: simd_quatf, duration: Float, lift: Float) {
            self.scoreIndex = scoreIndex; self.paints = paints; self.colour = colour; self.container = container
            self.pillar = pillar; self.brush = brush; self.glow = glow; self.trail = trail; self.from = from
            self.fromRotation = fromRotation; self.duration = duration; self.lift = lift
        }
    }

    init() {
        root.addChild(canvasRoot)
        root.addChild(sheetHolder)
        root.addChild(headAnchor)
        canvasRoot.addChild(frame)
        canvasRoot.addChild(canvasPlane)
        canvasRoot.addChild(revealPlane)
        canvasRoot.isEnabled = false
        sheetHolder.isEnabled = false
        canvasRoot.components.set(InputTargetComponent())
        canvasRoot.components.set(HoverEffectComponent())
        root.addChild(dark.ambience)
    }

    // MARK: Play

    func start() async {
        phase = .loading
        loadError = nil
        clearNotes()
        let song = song, painting = painting
        do {
            let (score, plan) = try await Task.detached(priority: .userInitiated) {
                (try Score.load(song), try PaintingPlan.load(painting))
            }.value
            self.score = score
            self.plan = plan
            assignments = StrokePlanner.assign(notes: score.notes, plan: plan)
            paletteColours = plan.palette.map { UIColor(red: CGFloat($0.color.x), green: CGFloat($0.color.y), blue: CGFloat($0.color.z), alpha: 1) }
            buildCanvas(plan: plan, painting: painting)
            follower = ScoreFollower(score: score)
        } catch {
            loadError = error.localizedDescription
            phase = .idle
            return
        }
        stepIndex = 0
        notesPlayed = 0
        painted = []
        finaleStarted = false
        revealStart = nil
        phase = .playing
    }

    func stop() {
        phase = .idle
        clearNotes()
    }

    private func clearNotes() {
        for note in rising.values { note.entity.removeFromParent() }
        for note in fading { note.entity.removeFromParent() }
        for flight in flights { flight.container.removeFromParent() }
        for item in transients { item.entity.removeFromParent() }
        rising.removeAll(); fading.removeAll(); flights.removeAll(); transients.removeAll()
    }

    // MARK: MIDI

    func noteOn(_ note: UInt8, velocity: UInt8) {
        guard let keyboardEntity else { return }
        rising[note].map(release)
        var scoreIndex: Int?
        if phase == .playing, var follower {
            switch follower.play(note) {
            case let .matched(index), let .relocated(index): scoreIndex = index
            case .wrong: break
            }
            self.follower = follower
            stepIndex = follower.stepIndex
        }
        let paint = scoreIndex.map { paletteColours[assignments[$0].paletteIndex] }
        let colour = paint.map(Effects.glowColour) ?? UIColor(white: 0.85, alpha: 1)
        let strength = Float(max(velocity, 30)) / 127
        let correct = scoreIndex != nil
        dark.press(note, colour: correct ? colour : UIColor(white: 0.5, alpha: 1))

        let core = ModelEntity(mesh: unitBox, materials: [Effects.pillar(Effects.bright(colour, 0.55), opacity: correct ? 0.95 : 0.35)])
        let halo = ModelEntity(mesh: unitBox, materials: [Effects.pillar(colour, opacity: correct ? 0.22 : 0.08)])
        let plate = ModelEntity(mesh: unitPlane, materials: [Effects.glow(colour, opacity: correct ? 0.9 : 0.3)])
        plate.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        let rise = RisingNote(note: note, scoreIndex: scoreIndex, colour: paint ?? colour, core: core, halo: halo, plate: plate)
        rise.entity.addChild(core)
        rise.entity.addChild(halo)
        rise.entity.addChild(plate)
        keyboardEntity.addChild(rise.entity)
        rising[note] = rise
        layout(rise)

        guard correct else { return }
        let width = geometry.keyWidth(note)
        let sparks = Entity()
        sparks.components.set(Effects.keySparks(colour, width: width * 0.7))
        rise.entity.addChild(sparks)
        rise.sparks = sparks
        // A burst off the key as it goes down, bigger when you play harder.
        let burst = Entity()
        var emitter = Effects.strikeBurst(colour)
        emitter.burstCount = Int(30 + 70 * strength)
        burst.components.set(emitter)
        burst.position = keyboardEntity.convert(position: geometry.keyTop(note) + [0, 0.004, -geometry.whiteKeyDepth * 0.15], to: nil)
        root.addChild(burst)
        burst.components[ParticleEmitterComponent.self]?.burst()
        transients.append((burst, now + 1.5))
    }

    func noteOff(_ note: UInt8) {
        dark.release(note)
        rising[note].map(release)
    }

    private func release(_ note: RisingNote) {
        rising[note.note] = nil
        note.sparks?.components[ParticleEmitterComponent.self]?.isEmitting = false
        guard let scoreIndex = note.scoreIndex, phase == .playing || phase == .finished else {
            fading.append(note)
            return
        }
        launchFlight(from: note, scoreIndex: scoreIndex)
    }

    // MARK: Per frame

    func update(deltaTime: Float, time: TimeInterval) {
        now = time
        let dt = min(deltaTime, 0.05)
        for note in rising.values {
            note.age += dt
            note.height = min(note.height + dt * 0.22, 0.34)
            layout(note)
        }
        for note in fading {
            note.age += dt
            note.lift += dt * 0.15
            layout(note)
            note.entity.components.set(OpacityComponent(opacity: max(0, 1 - note.age / 1.0)))
        }
        fading.removeAll { note in
            guard note.age > 1.0 else { return false }
            note.entity.removeFromParent()
            return true
        }
        updateFlights(dt)
        dark.update(deltaTime: dt)
        transients.removeAll { item in
            guard time > item.until else { return false }
            item.entity.removeFromParent()
            return true
        }
        canvas?.update(deltaTime: Double(dt), time: time)
        updateSheetHolder(dt)
        updateFinish(time)
    }

    private func layout(_ note: RisingNote) {
        let top = geometry.keyTop(note.note)
        let width = geometry.keyWidth(note.note)
        note.entity.position = [top.x, top.y + 0.002, top.z - geometry.whiteKeyDepth * 0.15]
        // A gentle shimmer while it's held.
        let pulse = 1 + 0.08 * sin(note.age * 9 + Float(note.note))
        let h = note.height
        note.core.scale = [width * 0.35, h, width * 0.25]
        note.core.position = [0, note.lift + h / 2, 0]
        note.halo.scale = [width * 1.1 * pulse, h * 1.08, width * 0.8 * pulse]
        note.halo.position = [0, note.lift + h * 0.54, 0]
        note.plate.scale = [width * 2.2 * pulse, width * 2.2 * pulse, 1]
        note.plate.position = [0, 0.001, 0]
    }

    // MARK: Flights

    private func launchFlight(from note: RisingNote, scoreIndex: Int) {
        let worldPosition = note.entity.convert(position: [0, note.height / 2, 0], to: nil)
        let rotation = note.entity.orientation(relativeTo: nil)
        let coreScale = note.core.scale(relativeTo: nil)
        let haloScale = note.halo.scale(relativeTo: nil)
        note.entity.removeFromParent()

        let container = Entity()
        container.position = worldPosition
        container.orientation = rotation
        // The column of light, carried along as it melts away.
        let pillar = Entity()
        let core = ModelEntity(mesh: unitBox, materials: note.core.model?.materials ?? [])
        core.scale = coreScale
        let halo = ModelEntity(mesh: unitBox, materials: note.halo.model?.materials ?? [])
        halo.scale = haloScale
        pillar.addChild(core)
        pillar.addChild(halo)
        container.addChild(pillar)

        var material = UnlitMaterial()
        material.color = .init(tint: note.colour, texture: brushTexture.map { .init($0) })
        material.blending = .transparent(opacity: .init(floatLiteral: 1))
        let brush = ModelEntity(mesh: unitPlane, materials: [material])
        brush.scale = [0.001, 0.001, 1]
        brush.components.set(OpacityComponent(opacity: 0))
        container.addChild(brush)

        let light = Effects.glowColour(note.colour)
        let glow = ModelEntity(mesh: unitPlane, materials: [Effects.glow(light, opacity: 0.55)])
        glow.position = [0, 0, -0.002]
        glow.scale = [0.001, 0.001, 1]
        container.addChild(glow)

        let trail = Entity()
        trail.components.set(Effects.trail(light))
        container.addChild(trail)
        root.addChild(container)

        let paints = !painted.contains(scoreIndex)
        if paints { painted.insert(scoreIndex) }
        let distance = simd_distance(worldPosition, canvasTargetWorld(scoreIndex))
        flights.append(Flight(scoreIndex: scoreIndex, paints: paints, colour: note.colour, container: container,
                              pillar: pillar, brush: brush, glow: glow, trail: trail, from: worldPosition,
                              fromRotation: rotation, duration: 0.95 + distance * 0.4,
                              lift: 0.18 + Float.random(in: 0...0.16)))
    }

    private func canvasPoint(_ pixel: SIMD2<Float>) -> SIMD3<Float> {
        guard let plan else { return .zero }
        return [(pixel.x / plan.size.x - 0.5) * canvasSize.x, (0.5 - pixel.y / plan.size.y) * canvasSize.y, 0.012]
    }

    private func canvasTargetWorld(_ scoreIndex: Int) -> SIMD3<Float> {
        canvasRoot.convert(position: canvasPoint(assignments[scoreIndex].target), to: nil)
    }

    private func updateFlights(_ dt: Float) {
        for flight in flights {
            flight.t += dt / flight.duration
            let t = min(flight.t, 1)
            let assignment = assignments[flight.scoreIndex]
            let target = canvasTargetWorld(flight.scoreIndex)
            // Lift off, swoop up and over, and come in to the canvas.
            let mid = (flight.from + target) / 2 + SIMD3<Float>(0, flight.lift, 0)
            let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            let a = flight.from + (mid - flight.from) * e
            let b = mid + (target - mid) * e
            flight.container.position = a + (b - a) * e

            // Turn from upright on the key to lying flat on the canvas, along the stroke's direction.
            let angle = atan2(-assignment.direction.y, assignment.direction.x)
            let canvasRotation = canvasRoot.orientation(relativeTo: nil) * simd_quatf(angle: angle, axis: [0, 0, 1])
            flight.container.orientation = simd_slerp(flight.fromRotation, canvasRotation, min(e * 1.4, 1))

            // The column of light melts into a brush stroke.
            let morph = smoothstep(0, 0.45, t)
            flight.pillar.scale = SIMD3(1 - morph * 0.5, 1 - morph * 0.93, 1 - morph * 0.5)
            flight.pillar.components.set(OpacityComponent(opacity: 1 - morph))
            let strokeLength: Float = 0.045 + 0.04 * min(Float(assignment.strokes.count) / 60, 1)
            let grow = smoothstep(0.1, 0.55, t)
            flight.brush.scale = [strokeLength * grow + 0.001, strokeLength * 0.3 * grow + 0.001, 1]
            flight.glow.scale = SIMD3(repeating: strokeLength * 1.6 * grow + 0.001) * SIMD3(1, 0.6, 1)
            if !flight.landed {
                flight.brush.components.set(OpacityComponent(opacity: grow))
            }

            if flight.t >= 1, !flight.landed {
                flight.landed = true
                flight.trail.components[ParticleEmitterComponent.self]?.isEmitting = false
                land(flight, assignment: assignment)
            }
            if flight.landed {
                let fade = max(0, 1 - (flight.t - 1) * flight.duration / 0.35)
                flight.brush.components.set(OpacityComponent(opacity: fade))
                flight.glow.components.set(OpacityComponent(opacity: fade))
            }
        }
        flights.removeAll { flight in
            // Leave a moment for the trail's last sparks to fade.
            guard flight.landed, (flight.t - 1) * flight.duration > 1.0 else { return false }
            flight.container.removeFromParent()
            return true
        }
    }

    private func land(_ flight: Flight, assignment: StrokeAssignment) {
        if flight.paints, let plan {
            notesPlayed = painted.count
            canvas?.paint(plan.palette[assignment.paletteIndex].strokes[assignment.strokes], over: 0.5)
        }
        let splash = Entity()
        splash.position = canvasPoint(assignment.target) + [0, 0, 0.01]
        splash.components.set(Effects.splash(flight.colour))
        let flash = Entity()
        flash.components.set(Effects.landingFlash(Effects.glowColour(flight.colour)))
        splash.addChild(flash)
        canvasRoot.addChild(splash)
        splash.components[ParticleEmitterComponent.self]?.burst()
        flash.components[ParticleEmitterComponent.self]?.burst()
        transients.append((splash, now + 1.6))
    }

    private func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: Finish

    private func updateFinish(_ time: TimeInterval) {
        guard phase == .playing || phase == .finished else { return }
        let noNotesInFlight = rising.values.allSatisfy { $0.scoreIndex == nil } && flights.allSatisfy(\.landed)
        if phase == .playing, follower?.isAtEnd == true, noNotesInFlight, !finaleStarted {
            finaleStarted = true
            // Anything skipped along the way gets painted now, in one last flourish.
            if let plan {
                let missing = assignments.indices.filter { !painted.contains($0) }
                for index in missing {
                    let a = assignments[index]
                    canvas?.paint(plan.palette[a.paletteIndex].strokes[a.strokes], over: 2.0)
                }
                painted.formUnion(missing)
                notesPlayed = painted.count
            }
        }
        if finaleStarted, phase == .playing, canvas?.isIdle == true {
            phase = .finished
            revealStart = time + 0.6
            let sparkles = Entity()
            sparkles.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
            sparkles.position = [0, 0, 0.02]
            sparkles.components.set(Effects.finale(width: canvasSize.x, height: canvasSize.y))
            canvasRoot.addChild(sparkles)
            sparkles.components[ParticleEmitterComponent.self]?.burst()
            transients.append((sparkles, time + 7))
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                sparkles.components[ParticleEmitterComponent.self]?.isEmitting = false
            }
        }
        // Once the last stroke is down, the real painting glazes in over the brushwork.
        if let revealStart, time > revealStart {
            let opacity = Float(min((time - revealStart) / 5, 1))
            revealPlane.isEnabled = true
            revealPlane.components.set(OpacityComponent(opacity: opacity * 0.92))
        }
    }

    // MARK: Canvas

    private func buildCanvas(plan: PaintingPlan, painting: ApresPainting) {
        let canvas = BrushCanvas(plan: plan, dark: darkRoom)
        self.canvas = canvas
        let height = Self.canvasWidth * plan.size.y / plan.size.x
        canvasSize = [Self.canvasWidth, height]

        var material = UnlitMaterial()
        if let texture = canvas.texture { material.color = .init(tint: .white, texture: .init(texture)) }
        canvasPlane.model = ModelComponent(mesh: .generatePlane(width: canvasSize.x, height: canvasSize.y), materials: [material])

        revealPlane.isEnabled = false
        revealPlane.components.set(OpacityComponent(opacity: 0))
        if let image = painting.finishedImage?.cgImage,
           let texture = try? TextureResource.generate(from: image, options: .init(semantic: .color)) {
            var reveal = UnlitMaterial()
            reveal.color = .init(tint: .white, texture: .init(texture))
            reveal.blending = .transparent(opacity: .init(floatLiteral: 1))
            revealPlane.model = ModelComponent(mesh: .generatePlane(width: canvasSize.x, height: canvasSize.y), materials: [reveal])
            revealPlane.position = [0, 0, 0.002]
        }

        // A slim gilded frame.
        frame.children.removeAll()
        // In the dark room it's a hairline of light instead.
        let gold = darkRoom ? Self.unlit(UIColor(red: 1, green: 0.86, blue: 0.6, alpha: 1), opacity: 0.55)
                            : Self.unlit(UIColor(red: 0.62, green: 0.48, blue: 0.24, alpha: 1), opacity: 1)
        let bar: Float = darkRoom ? 0.003 : 0.035
        for (size, position) in [
            (SIMD3<Float>(canvasSize.x + bar * 2, bar, 0.03), SIMD3<Float>(0, canvasSize.y / 2 + bar / 2, 0)),
            (SIMD3<Float>(canvasSize.x + bar * 2, bar, 0.03), SIMD3<Float>(0, -canvasSize.y / 2 - bar / 2, 0)),
            (SIMD3<Float>(bar, canvasSize.y, 0.03), SIMD3<Float>(canvasSize.x / 2 + bar / 2, 0, 0)),
            (SIMD3<Float>(bar, canvasSize.y, 0.03), SIMD3<Float>(-canvasSize.x / 2 - bar / 2, 0, 0)),
        ] {
            let piece = ModelEntity(mesh: .generateBox(size: size), materials: [gold])
            piece.position = position
            frame.addChild(piece)
        }
        let back = ModelEntity(mesh: .generateBox(width: canvasSize.x, height: canvasSize.y, depth: 0.01),
                               materials: [Self.unlit(UIColor(white: darkRoom ? 0 : 0.1, alpha: 1), opacity: 1)])
        back.position = [0, 0, -0.008]
        frame.addChild(back)
        canvasRoot.components.set(CollisionComponent(shapes: [.generateBox(width: canvasSize.x + 0.07, height: canvasSize.y + 0.07, depth: 0.04)]))
        canvasRoot.isEnabled = true
        if !canvasPlaced { placeCanvas() }
    }

    /// Stand the canvas up about a metre behind the piano, raised above it, facing you.
    func placeCanvas() {
        guard let keyboardEntity else { return }
        let height = canvasSize.y
        let local = SIMD3<Float>(geometry.centerX, 0.22 + height / 2, -geometry.whiteKeyDepth - 1.0)
        canvasRoot.position = keyboardEntity.convert(position: local, to: nil)
        // Keep it upright: only the keyboard's heading.
        let forward = keyboardEntity.convert(direction: [0, 0, 1], to: nil)
        let yaw = atan2(forward.x, forward.z)
        canvasRoot.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0])
        canvasPlaced = true
    }

    // MARK: Dragging the canvas

    func isCanvas(_ entity: Entity) -> Bool {
        var current: Entity? = entity
        while let e = current {
            if e === canvasRoot { return true }
            current = e.parent
        }
        return false
    }

    func dragCanvas(to handPosition: SIMD3<Float>) {
        if dragStart == nil { dragStart = (canvasRoot.position(relativeTo: nil), handPosition) }
        guard let dragStart else { return }
        canvasRoot.setPosition(dragStart.entity + (handPosition - dragStart.hand) * 1.5, relativeTo: nil)
        // Keep facing you as it moves.
        if let head = devicePose() {
            let headPosition = SIMD3<Float>(head.columns.3.x, head.columns.3.y, head.columns.3.z)
            let toHead = headPosition - canvasRoot.position(relativeTo: nil)
            canvasRoot.orientation = simd_quatf(angle: atan2(toHead.x, toHead.z), axis: [0, 1, 0])
        }
        canvasPlaced = true
    }

    func endDrag() { dragStart = nil }

    // MARK: Sheet music placement

    private func updateSheetHolder(_ dt: Float) {
        let visible = showSheetMusic && (phase == .playing || phase == .finished)
        sheetHolder.isEnabled = visible
        guard visible else { return }
        // Low in your view, tilted up toward you, following with a little lag so it feels calm.
        let offset = SIMD3<Float>(0, -0.3, -0.85)
        if let head = devicePose() {
            if sheetHolder.parent !== root { root.addChild(sheetHolder) }
            let headPosition = SIMD3<Float>(head.columns.3.x, head.columns.3.y, head.columns.3.z)
            var forward = -SIMD3<Float>(head.columns.2.x, 0, head.columns.2.z)
            if length(forward) < 0.01 { forward = [0, 0, -1] }
            forward = normalize(forward)
            let yaw = atan2(-forward.x, -forward.z)
            let targetRotation = simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: 0.3, axis: [1, 0, 0])
            let target = headPosition + forward * -offset.z + SIMD3<Float>(0, offset.y, 0)
            let k = min(dt * 3, 1)
            sheetHolder.position += (target - sheetHolder.position) * k
            sheetHolder.orientation = simd_slerp(sheetHolder.orientation, targetRotation, k)
        } else {
            if sheetHolder.parent !== headAnchor { headAnchor.addChild(sheetHolder) }
            sheetHolder.position = offset
            sheetHolder.orientation = simd_quatf(angle: 0.3, axis: [1, 0, 0])
        }
    }

    // MARK: Helpers

    private static func unlit(_ colour: UIColor, opacity: Float) -> UnlitMaterial {
        var material = UnlitMaterial(color: colour)
        if opacity < 1 { material.blending = .transparent(opacity: .init(floatLiteral: opacity)) }
        return material
    }

    /// A white brush-stroke mark with tapered ends and bristle streaks; tinted per paint colour.
    private static func makeBrushTexture() -> TextureResource? {
        let w = 256, h = 72
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var rng = SystemRandomNumberGenerator()
        for i in 0..<46 {
            let y = CGFloat(h) * (0.18 + 0.64 * CGFloat(i) / 45)
            let centre = abs(y - CGFloat(h) / 2) / (CGFloat(h) / 2)
            let start = CGFloat(10 + Int.random(in: 0...28, using: &rng)) + centre * 30
            let end = CGFloat(w - 8 - Int.random(in: 0...40, using: &rng)) - centre * 24
            ctx.setStrokeColor(UIColor(white: 1, alpha: CGFloat.random(in: 0.45...0.95, using: &rng) * (1 - centre * 0.5)).cgColor)
            ctx.setLineWidth(CGFloat.random(in: 1.2...2.6, using: &rng))
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: start, y: y))
            ctx.addQuadCurve(to: CGPoint(x: end, y: y + CGFloat.random(in: -3...3, using: &rng)),
                             control: CGPoint(x: (start + end) / 2, y: y + CGFloat.random(in: -4...4, using: &rng)))
            ctx.strokePath()
        }
        guard let image = ctx.makeImage() else { return nil }
        return try? TextureResource.generate(from: image, options: .init(semantic: .color))
    }
}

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
    private(set) var notesPlayed = 0
    private(set) var playedNotes: Set<Int> = []
    /// Paint colour of each score note, for the sheet music highlights.
    private(set) var noteColours: [Color] = []
    private(set) var loadError: String?
    var totalNotes: Int { score?.notes.count ?? 0 }
    var currentStep: ScoreStep? {
        guard let score, stepIndex < score.steps.count else { return nil }
        return score.steps[stepIndex]
    }

    // MARK: Scene

    /// World space.
    @ObservationIgnored let root = Entity()
    /// Keyboard space (parented under the calibrated keyboard by AppModel).
    @ObservationIgnored let keyboardRoot = Entity()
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
    @ObservationIgnored private var planPaintingID: String?
    @ObservationIgnored private var assignments: [StrokeAssignment] = []
    @ObservationIgnored private var pending: Set<Int> = []
    @ObservationIgnored private var canvasSize: SIMD2<Float> = [1.2, 0.9]
    @ObservationIgnored private var canvasPlaced = false
    @ObservationIgnored private var rising: [UInt8: RisingNote] = [:]
    @ObservationIgnored private var fading: [RisingNote] = []
    @ObservationIgnored private var flights: [Flight] = []
    @ObservationIgnored private var revealStart: TimeInterval?
    @ObservationIgnored private var paletteColours: [UIColor] = []
    @ObservationIgnored private let unitBox = MeshResource.generateBox(size: 1)
    @ObservationIgnored private let brushMesh = MeshResource.generatePlane(width: 1, height: 1)
    @ObservationIgnored private let brushTexture = ApresStage.makeBrushTexture()
    @ObservationIgnored private var dragStart: (entity: SIMD3<Float>, hand: SIMD3<Float>)?

    static let canvasWidth: Float = 1.2

    private final class RisingNote {
        let note: UInt8
        let scoreIndex: Int?      // nil for a wrong note
        let entity: Entity
        let colour: UIColor
        var height: Float = 0.006
        var lift: Float = 0          // after release (wrong notes drift up and fade)
        var age: Float = 0
        init(note: UInt8, scoreIndex: Int?, entity: Entity, colour: UIColor) {
            self.note = note; self.scoreIndex = scoreIndex; self.entity = entity; self.colour = colour
        }
    }

    private final class Flight {
        let scoreIndex: Int
        let container: Entity
        let bar: ModelEntity
        let brush: ModelEntity
        let from: SIMD3<Float>
        let barScale: SIMD3<Float>
        let fromRotation: simd_quatf
        var t: Float = 0
        var landed = false
        let duration: Float
        init(scoreIndex: Int, container: Entity, bar: ModelEntity, brush: ModelEntity, from: SIMD3<Float>,
             barScale: SIMD3<Float>, fromRotation: simd_quatf, duration: Float) {
            self.scoreIndex = scoreIndex; self.container = container; self.bar = bar; self.brush = brush
            self.from = from; self.barScale = barScale; self.fromRotation = fromRotation; self.duration = duration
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
            noteColours = assignments.map { Color(uiColor: paletteColours[$0.paletteIndex]) }
            buildCanvas(plan: plan, painting: painting)
        } catch {
            loadError = error.localizedDescription
            phase = .idle
            return
        }
        stepIndex = 0
        notesPlayed = 0
        playedNotes = []
        pending = Set(currentStep?.noteIndices ?? [])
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
        rising.removeAll(); fading.removeAll(); flights.removeAll()
    }

    // MARK: MIDI

    func noteOn(_ note: UInt8, velocity: UInt8) {
        guard let keyboardEntity else { return }
        rising[note].map(release)
        var scoreIndex: Int?
        if phase == .playing, let score, let match = pending.first(where: { score.notes[$0].midi == note }) {
            scoreIndex = match
            pending.remove(match)
            playedNotes.insert(match)
            notesPlayed += 1
            if pending.isEmpty { advanceStep() }
        }
        let colour = scoreIndex.map { paletteColours[assignments[$0].paletteIndex] } ?? UIColor(white: 0.92, alpha: 1)
        let entity = Entity()
        let core = ModelEntity(mesh: unitBox, materials: [Self.unlit(colour, opacity: scoreIndex == nil ? 0.45 : 0.95)])
        entity.addChild(core)
        if scoreIndex != nil {
            let halo = ModelEntity(mesh: unitBox, materials: [Self.unlit(colour, opacity: 0.18)])
            halo.scale = [1.9, 1.0, 1.5]
            entity.addChild(halo)
        }
        keyboardEntity.addChild(entity)
        let rise = RisingNote(note: note, scoreIndex: scoreIndex, entity: entity, colour: colour)
        rising[note] = rise
        layout(rise)
    }

    func noteOff(_ note: UInt8) {
        rising[note].map(release)
    }

    private func advanceStep() {
        guard let score else { return }
        stepIndex += 1
        pending = stepIndex < score.steps.count ? Set(score.steps[stepIndex].noteIndices) : []
    }

    private func release(_ note: RisingNote) {
        rising[note.note] = nil
        guard let scoreIndex = note.scoreIndex, phase == .playing || phase == .finished else {
            fading.append(note)
            return
        }
        launchFlight(from: note, scoreIndex: scoreIndex)
    }

    // MARK: Per frame

    func update(deltaTime: Float, time: TimeInterval) {
        let dt = min(deltaTime, 0.05)
        for note in rising.values {
            note.height = min(note.height + dt * 0.16, 0.3)
            layout(note)
        }
        for note in fading {
            note.age += dt
            note.lift += dt * 0.12
            layout(note)
            note.entity.components.set(OpacityComponent(opacity: max(0, 1 - note.age / 1.2)))
        }
        fading.removeAll { note in
            guard note.age > 1.2 else { return false }
            note.entity.removeFromParent()
            return true
        }
        updateFlights(dt)
        canvas?.update(deltaTime: Double(dt), time: time)
        updateSheetHolder(dt)
        updateFinish(time)
    }

    private func layout(_ note: RisingNote) {
        let top = geometry.keyTop(note.note)
        let width = geometry.keyWidth(note.note) * 0.7
        note.entity.position = [top.x, top.y + note.lift + note.height / 2 + 0.003, top.z - geometry.whiteKeyDepth * 0.15]
        note.entity.scale = [width, note.height, width * 0.6]
    }

    // MARK: Flights

    private func launchFlight(from note: RisingNote, scoreIndex: Int) {
        let worldTransform = note.entity.transformMatrix(relativeTo: nil)
        let from = SIMD3<Float>(worldTransform.columns.3.x, worldTransform.columns.3.y, worldTransform.columns.3.z)
        let barScale = note.entity.scale(relativeTo: nil)
        let rotation = note.entity.orientation(relativeTo: nil)
        note.entity.removeFromParent()

        let container = Entity()
        container.position = from
        container.orientation = rotation
        let bar = ModelEntity(mesh: unitBox, materials: [Self.unlit(note.colour, opacity: 0.95)])
        bar.scale = barScale
        container.addChild(bar)

        var material = UnlitMaterial()
        material.color = .init(tint: note.colour, texture: brushTexture.map { .init($0) })
        material.blending = .transparent(opacity: .init(floatLiteral: 1))
        let brush = ModelEntity(mesh: brushMesh, materials: [material])
        brush.scale = [0.001, 0.001, 1]
        brush.components.set(OpacityComponent(opacity: 0))
        container.addChild(brush)
        root.addChild(container)

        let distance = simd_distance(from, canvasTargetWorld(scoreIndex))
        flights.append(Flight(scoreIndex: scoreIndex, container: container, bar: bar, brush: brush, from: from,
                              barScale: barScale, fromRotation: rotation, duration: 0.9 + distance * 0.45))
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
            // Arc up and over toward the canvas.
            let mid = (flight.from + target) / 2 + SIMD3<Float>(0, 0.22, 0)
            let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            let a = flight.from + (mid - flight.from) * e
            let b = mid + (target - mid) * e
            flight.container.position = a + (b - a) * e

            // Turn from upright on the key to lying flat on the canvas, along the stroke's direction.
            let angle = atan2(-assignment.direction.y, assignment.direction.x)
            let canvasRotation = canvasRoot.orientation(relativeTo: nil) * simd_quatf(angle: angle, axis: [0, 0, 1])
            flight.container.orientation = simd_slerp(flight.fromRotation, canvasRotation, min(e * 1.4, 1))

            // The bar of light melts into a brush stroke.
            let morph = min(t / 0.45, 1)
            flight.bar.scale = flight.barScale * SIMD3(1 - morph * 0.6, 1 - morph * 0.95, 1 - morph * 0.6)
            flight.bar.components.set(OpacityComponent(opacity: 1 - morph))
            let strokeLength = 0.05 + 0.06 * min(Float(assignment.strokes.count) / 40, 1)
            let grow = smoothstep(0.1, 0.6, t)
            flight.brush.scale = [strokeLength * grow + 0.001, strokeLength * 0.28 * grow + 0.001, 1]
            if !flight.landed {
                flight.brush.components.set(OpacityComponent(opacity: grow))
            }

            if flight.t >= 1, !flight.landed {
                flight.landed = true
                if let plan {
                    canvas?.paint(plan.palette[assignment.paletteIndex].strokes[assignment.strokes], over: 0.45)
                }
            }
            if flight.landed {
                let fade = max(0, 1 - (flight.t - 1) * flight.duration / 0.35)
                flight.brush.components.set(OpacityComponent(opacity: fade))
            }
        }
        flights.removeAll { flight in
            guard flight.landed, (flight.t - 1) * flight.duration > 0.35 else { return false }
            flight.container.removeFromParent()
            return true
        }
    }

    private func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: Finish

    private func updateFinish(_ time: TimeInterval) {
        if phase == .playing, let score, stepIndex >= score.steps.count, rising.values.allSatisfy({ $0.scoreIndex == nil }), flights.isEmpty {
            canvas?.flush()
            phase = .finished
            revealStart = time + 0.8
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
        let canvas = BrushCanvas(plan: plan)
        self.canvas = canvas
        let height = Self.canvasWidth * plan.size.y / plan.size.x
        canvasSize = [Self.canvasWidth, height]

        var material = UnlitMaterial()
        if let texture = canvas.texture { material.color = .init(tint: .white, texture: .init(texture)) }
        canvasPlane.model = ModelComponent(mesh: .generatePlane(width: canvasSize.x, height: canvasSize.y), materials: [material])

        revealPlane.isEnabled = false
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
        let gold = Self.unlit(UIColor(red: 0.62, green: 0.48, blue: 0.24, alpha: 1), opacity: 1)
        let bar: Float = 0.035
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
                               materials: [Self.unlit(UIColor(white: 0.1, alpha: 1), opacity: 1)])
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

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
    /// The pill's eye: hides every visual (notes, sheet music, canvas, flights) while the piece
    /// carries on underneath, so they're all back as they were when you show them again.
    var visualsHidden = false {
        didSet {
            root.isEnabled = !visualsHidden
            notesLayer.isEnabled = !visualsHidden
        }
    }
    /// Holds the notes rising off the keys; lives in keyboard space.
    @ObservationIgnored let notesLayer = Entity()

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
    /// Holds the sheet music panel; follows your head until you move it by its grab bar.
    @ObservationIgnored let sheetHolder = Entity()
    /// A bar under the sheet music, like a window's: pinch and drag it to put the music anywhere.
    @ObservationIgnored private let sheetHandle = ModelEntity(
        mesh: .generateBox(width: 0.16, height: 0.012, depth: 0.004, cornerRadius: 0.006),
        materials: [UnlitMaterial(color: UIColor(white: 0.85, alpha: 1))])
    @ObservationIgnored private var sheetHandleFitted = false
    /// Bottom edge of the music panel below the holder's origin (metres), once measured.
    @ObservationIgnored private var sheetPanelBottom: Float = -0.1
    /// Which way the sheet music faces this piece: worked out once, toward your eyes.
    @ObservationIgnored private var sheetFacing: simd_quatf?
    @ObservationIgnored private var sheetDragStart: (entity: SIMD3<Float>, hand: SIMD3<Float>)?
    /// Once moved, the sheet music stays exactly where you left it (for the rest of the session).
    private(set) var sheetPlaced = false
    @ObservationIgnored weak var keyboardEntity: Entity?
    @ObservationIgnored var geometry = KeyboardGeometry()
    @ObservationIgnored var devicePose: () -> simd_float4x4? = { nil }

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
    @ObservationIgnored private var feeding: [RisingNote] = []
    @ObservationIgnored private var flights: [RibbonFlight] = []
    /// What the note looks like in flight.
    var brushBody: BrushBody = BrushBody(rawValue: UserDefaults.standard.string(forKey: "BrushBody") ?? "") ?? .thread {
        didSet { UserDefaults.standard.set(brushBody.rawValue, forKey: "BrushBody") }
    }
    /// What notes leave in the air.
    var accent: Accent = Accent(rawValue: UserDefaults.standard.string(forKey: "Accent") ?? "") ?? .droplets {
        didSet { UserDefaults.standard.set(accent.rawValue, forKey: "Accent") }
    }
    /// How notes travel to the canvas.
    var flightStyle: FlightStyle = FlightStyle(rawValue: UserDefaults.standard.string(forKey: "FlightStyle") ?? "") ?? .calligraphy {
        didSet { UserDefaults.standard.set(flightStyle.rawValue, forKey: "FlightStyle") }
    }
    @ObservationIgnored private var transients: [(entity: Entity, until: TimeInterval)] = []
    @ObservationIgnored private var finaleStarted = false
    @ObservationIgnored private var revealStart: TimeInterval?
    @ObservationIgnored private var now: TimeInterval = 0
    @ObservationIgnored private var paletteColours: [UIColor] = []
    @ObservationIgnored private let unitBox = MeshResource.generateBox(size: 1)
    @ObservationIgnored private let unitPlane = MeshResource.generatePlane(width: 1, height: 1)
    @ObservationIgnored private let brushTexture = ApresStage.makeBrushTexture()
    /// The black room: the real room is hidden and a lit piano stands in for the real one.
    var darkRoom = true { didSet { dark.isEnabled = darkRoom } }
    @ObservationIgnored let dark = DarkRoom()
    @ObservationIgnored private var dragStart: (entity: SIMD3<Float>, hand: SIMD3<Float>)?

    static let canvasWidth: Float = 0.9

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

    init() {
        root.addChild(canvasRoot)
        root.addChild(sheetHolder)
        canvasRoot.addChild(frame)
        canvasRoot.addChild(canvasPlane)
        canvasRoot.addChild(revealPlane)
        canvasRoot.isEnabled = false
        sheetHolder.isEnabled = false
        dark.isEnabled = darkRoom   // didSet doesn't run for the initial value
        canvasRoot.components.set(InputTargetComponent())
        canvasRoot.components.set(HoverEffectComponent())
        sheetHandle.components.set(OpacityComponent(opacity: 0.6))
        sheetHandle.components.set(InputTargetComponent())
        sheetHandle.components.set(HoverEffectComponent())
        // Generous hit area so it's easy to pinch.
        sheetHandle.components.set(CollisionComponent(shapes: [.generateBox(width: 0.24, height: 0.05, depth: 0.03)]))
        sheetHolder.addChild(sheetHandle)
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
        // Each piece starts with the canvas and sheet music back in their places by the keyboard.
        canvasPlaced = false
        sheetPlaced = false
        sheetFacing = nil
        painted = []
        finaleStarted = false
        revealStart = nil
        phase = .playing
    }

    func stop() {
        phase = .idle
        visualsHidden = false
        clearNotes()
    }

    private func clearNotes() {
        for note in rising.values { note.entity.removeFromParent() }
        for note in fading { note.entity.removeFromParent() }
        for note in feeding { note.entity.removeFromParent() }
        feeding.removeAll()
        for flight in flights { flight.entity.removeFromParent() }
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
        notesLayer.addChild(rise.entity)
        rising[note] = rise
        layout(rise)

        guard correct else { return }
        let width = geometry.keyWidth(note)
        if let held = accent.held(Effects.bright(paint ?? colour, 0.1), width: width * 0.7) {
            let sparks = Entity()
            sparks.components.set(held)
            rise.entity.addChild(sparks)
            rise.sparks = sparks
        }
        _ = strength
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
        let dt = min(deltaTime, 0.1)
        for note in rising.values {
            note.age += dt
            // No ceiling: the bar keeps growing for as long as the key is held.
            note.height += dt * 0.22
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
        // Released bars feed into their threads from the top: the bottom lifts off the key and
        // rises at the thread's pace until the whole bar has been drawn up.
        for note in feeding {
            note.age += dt
            let eaten = min(dt * RibbonFlight.climbSpeed, note.height)
            note.lift += eaten
            note.height -= eaten
            layout(note)
            note.plate.components.set(OpacityComponent(opacity: max(0, 1 - note.lift / 0.06)))
        }
        feeding.removeAll { note in
            guard note.height <= 0.001 else { return false }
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
        if canvasRoot.isEnabled { placeCanvas() }
        updateFinish(time)
    }

    /// Notes grow up and back, leaning away from you at 45°, rather than straight up.
    static let riseTilt = simd_quatf(angle: -.pi / 4, axis: [1, 0, 0])
    static let riseAxis = riseTilt.act([0, 1, 0])

    private func layout(_ note: RisingNote) {
        let top = geometry.keyTop(note.note)
        let width = geometry.keyWidth(note.note)
        note.entity.position = [top.x, top.y + 0.002, top.z - geometry.whiteKeyDepth * 0.15]
        // A gentle shimmer while it's held.
        let pulse = 1 + 0.08 * sin(note.age * 9 + Float(note.note))
        let h = note.height
        note.core.scale = [width * 0.35, h, width * 0.25]
        note.core.orientation = Self.riseTilt
        note.core.position = Self.riseAxis * (note.lift + h / 2)
        note.halo.scale = [width * 1.1 * pulse, h * 1.08, width * 0.8 * pulse]
        note.halo.orientation = Self.riseTilt
        note.halo.position = Self.riseAxis * (note.lift + h * 0.54)
        note.plate.scale = [width * 2.2 * pulse, width * 2.2 * pulse, 1]
        note.plate.position = [0, 0.001, 0]
    }

    // MARK: Flights

    private func launchFlight(from note: RisingNote, scoreIndex: Int) {
        guard let plan, let keyboardEntity else { note.entity.removeFromParent(); return }
        let base = note.entity.convert(position: Self.riseAxis * note.lift, to: nil)
        let top = note.entity.convert(position: Self.riseAxis * (note.lift + note.height), to: nil)
        let right = simd_normalize(keyboardEntity.convert(direction: [1, 0, 0], to: nil))
        let width = geometry.keyWidth(note.note)
        feeding.append(note)

        let assignment = assignments[scoreIndex]
        let paints = !painted.contains(scoreIndex)
        if paints { painted.insert(scoreIndex) }
        let strokes = paints ? Array(plan.palette[assignment.paletteIndex].strokes[assignment.strokes]) : []
        let stops = Self.stops(for: strokes, style: flightStyle, assignment: assignment) { canvasPoint($0) }
        let meanWidth = strokes.isEmpty ? 6 : strokes.map(\.width).reduce(0, +) / Float(strokes.count)
        let strokeWidth = min(max(meanWidth / plan.size.x * canvasSize.x * 1.6, 0.006), 0.03)

        let setup = RibbonFlight.Setup(style: flightStyle, body: brushBody, accent: accent,
                                       colour: Effects.bright(note.colour, darkRoom ? 0.18 : 0.05), paint: note.colour, glow: Effects.glowColour(note.colour),
                                       pillarBase: base, pillarTop: top, keyRight: right, keyWidth: width,
                                       stops: stops, strokeWidth: strokeWidth)
        let flight = RibbonFlight(scoreIndex: scoreIndex, paints: paints, setup: setup, canvas: canvasRoot,
                                  glowMaterial: Effects.glow(Effects.glowColour(note.colour), opacity: 0.9))
        let colour = note.colour
        flight.onPaint = { [weak self] strokes in
            guard let self, !strokes.isEmpty else { return }
            self.canvas?.paint(strokes, over: 0.3)
            self.notesPlayed = self.painted.count
        }
        flight.onTouch = { [weak self] point in self?.touchDown(at: point, colour: colour) }
        root.addChild(flight.entity)
        flights.append(flight)
    }

    /// Group a note's strokes into the stops its ribbon passes through, in the order the style
    /// paints them.
    private static func stops(for strokes: [PlannedStroke], style: FlightStyle, assignment: StrokeAssignment,
                              point: (SIMD2<Float>) -> SIMD3<Float>) -> [(point: SIMD3<Float>, strokes: [PlannedStroke])] {
        guard !strokes.isEmpty else { return [(point(assignment.target), [])] }
        func centre(_ s: PlannedStroke) -> SIMD2<Float> { s.points.reduce(.zero, +) / Float(max(s.points.count, 1)) }
        let centres = strokes.map(centre)
        let mid = centres.reduce(.zero, +) / Float(centres.count)
        var order = Array(strokes.indices)
        switch style {
        case .ribbon:
            // Nearest neighbour, starting from the top-left of the patch: a scrubbing brush.
            var rest = Set(order), path: [Int] = []
            var current = order.min { centres[$0].x + centres[$0].y < centres[$1].x + centres[$1].y }!
            while true {
                path.append(current); rest.remove(current)
                guard let next = rest.min(by: { simd_distance(centres[$0], centres[current]) < simd_distance(centres[$1], centres[current]) }) else { break }
                current = next
            }
            order = path
        case .comet:
            // Around the centre and inward: a little vortex.
            order.sort {
                let a = centres[$0] - mid, b = centres[$1] - mid
                let ka = atan2(a.y, a.x) - simd_length(a) * 0.08, kb = atan2(b.y, b.x) - simd_length(b) * 0.08
                return ka < kb
            }
        case .calligraphy:
            // One long sweep along the brush direction.
            let d = assignment.direction
            order.sort { simd_dot(centres[$0], d) < simd_dot(centres[$1], d) }
        }
        let groups = min(order.count, 22)
        var result: [(point: SIMD3<Float>, strokes: [PlannedStroke])] = []
        for g in 0..<groups {
            let lo = g * order.count / groups, hi = (g + 1) * order.count / groups
            let members = order[lo..<hi]
            let c = members.map { centres[$0] }.reduce(.zero, +) / Float(members.count)
            result.append((point(c), members.map { strokes[$0] }))
        }
        return result
    }

    private func canvasPoint(_ pixel: SIMD2<Float>) -> SIMD3<Float> {
        guard let plan else { return .zero }
        return [(pixel.x / plan.size.x - 0.5) * canvasSize.x, (0.5 - pixel.y / plan.size.y) * canvasSize.y, 0.012]
    }

    private func updateFlights(_ dt: Float) {
        for flight in flights { flight.update(deltaTime: dt) }
        flights.removeAll { flight in
            guard flight.finished else { return false }
            flight.entity.removeFromParent()
            return true
        }
    }

    private func touchDown(at world: SIMD3<Float>, colour: UIColor) {
        guard let landing = accent.landing(colour) else { return }
        let splash = Entity()
        splash.position = canvasRoot.convert(position: world, from: nil) + [0, 0, 0.01]
        splash.components.set(landing)
        canvasRoot.addChild(splash)
        splash.components[ParticleEmitterComponent.self]?.burst()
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
        placeCanvas()
    }

    /// Stand the canvas up about a metre behind the piano, raised above it, facing you.
    /// Until you drag it, the canvas follows the keyboard every frame (so it's right even if the
    /// keyboard's saved position is found after play starts), square to the keys.
    func placeCanvas() {
        guard !canvasPlaced, let keyboardEntity else { return }
        let height = canvasSize.y
        let local = SIMD3<Float>(geometry.centerX, 0.22 + height / 2, -geometry.whiteKeyDepth - 1.4)
        canvasRoot.setPosition(keyboardEntity.convert(position: local, to: nil), relativeTo: nil)
        canvasRoot.setOrientation(Self.keyboardHeading(keyboardEntity), relativeTo: nil)
    }

    /// Turn (yaw) and tilt (pitch) so a panel at `position` faces `eye` square on.
    private static func facing(from position: SIMD3<Float>, toward eye: SIMD3<Float>) -> simd_quatf {
        let toEye = normalize(eye - position)
        return simd_quatf(angle: atan2(toEye.x, toEye.z), axis: [0, 1, 0])
            * simd_quatf(angle: -asin(toEye.y), axis: [1, 0, 0])
    }

    /// The keyboard's heading only, so things placed by it stand upright and parallel to the keys
    /// even if the saved keyboard pose has a slight tilt.
    private static func keyboardHeading(_ keyboardEntity: Entity) -> simd_quatf {
        let forward = keyboardEntity.convert(direction: [0, 0, 1], to: nil)
        return simd_quatf(angle: atan2(forward.x, forward.z), axis: [0, 1, 0])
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
        fitSheetHandle()
        if sheetPlaced { return }
        // Like a music stand: upright, centred along the keyboard, standing just behind the far
        // (top) edge of the keys with its grab bar clear of them. Follows the keyboard, not your head.
        guard let keyboardEntity else { return }
        if sheetHolder.parent !== root { root.addChild(sheetHolder) }
        let local = SIMD3<Float>(geometry.centerX, 0.08 - sheetPanelBottom, -geometry.whiteKeyDepth - 0.22)
        let position = keyboardEntity.convert(position: local, to: nil)
        sheetHolder.setPosition(position, relativeTo: nil)
        // Square to the keyboard, tilted back so it's perpendicular to your line of sight as play
        // starts (most comfortable to read), then held there so it doesn't swim as you look around.
        if sheetFacing == nil, let head = devicePose() {
            let heading = Self.keyboardHeading(keyboardEntity)
            let toEye = SIMD3<Float>(head.columns.3.x, head.columns.3.y, head.columns.3.z) - position
            let forward = heading.act([0, 0, 1])
            let tilt = -atan2(toEye.y, max(simd_dot(toEye, forward), 0.05))
            sheetFacing = heading * simd_quatf(angle: tilt, axis: [1, 0, 0])
        }
        sheetHolder.setOrientation(sheetFacing ?? Self.keyboardHeading(keyboardEntity), relativeTo: nil)
    }

    func isSheetHandle(_ entity: Entity) -> Bool { entity === sheetHandle }


    func dragSheet(to handPosition: SIMD3<Float>) {
        if sheetHolder.parent !== root { root.addChild(sheetHolder, preservingWorldTransform: true) }
        if sheetDragStart == nil { sheetDragStart = (sheetHolder.position(relativeTo: nil), handPosition) }
        guard let sheetDragStart else { return }
        sheetHolder.setPosition(sheetDragStart.entity + (handPosition - sheetDragStart.hand), relativeTo: nil)
        // Turn and tilt to face your eyes from wherever it's put, so it's readable high or low.
        if let head = devicePose() {
            let headPosition = SIMD3<Float>(head.columns.3.x, head.columns.3.y, head.columns.3.z)
            sheetHolder.setOrientation(Self.facing(from: sheetHolder.position(relativeTo: nil), toward: headPosition), relativeTo: nil)
        }
        sheetPlaced = true
    }

    func endSheetDrag() { sheetDragStart = nil }

    /// Back to its place behind the keys, facing you.
    func resetSheetPlacement() {
        sheetPlaced = false
        sheetDragStart = nil
        sheetFacing = nil
    }

    /// Sits the grab bar just under the music once the panel's size is known.
    private func fitSheetHandle() {
        guard !sheetHandleFitted else { return }
        let panel = sheetHolder.children.filter { $0 !== sheetHandle }
            .map { $0.visualBounds(relativeTo: sheetHolder) }
            .filter { !$0.isEmpty }
            .reduce(nil as BoundingBox?) { $0?.union($1) ?? $1 }
        guard let panel, panel.extents.y > 0.01 else { return }
        sheetHandle.position = [panel.center.x, panel.min.y - 0.03, panel.center.z]
        sheetPanelBottom = panel.min.y
        sheetHandleFitted = true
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

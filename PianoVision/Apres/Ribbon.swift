import Metal
import RealityKit
import UIKit

/// How a released note travels to the canvas and paints itself on.
enum FlightStyle: String, CaseIterable, Identifiable {
    /// The column of light peels off into a silk ribbon that turns a loop-the-loop, dives in and
    /// drags itself across the canvas like a loaded brush.
    case ribbon
    /// A tight corkscrew of light with a glittering tail that spirals onto the canvas, swirling the
    /// paint on in a little vortex.
    case comet
    /// A calligrapher's flourish: the ribbon swells and thins with its angle like a pen nib, writes
    /// an S through the air, and lays the paint down in one long sweep.
    case calligraphy

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ribbon: "Ribbon"
        case .comet: "Comet"
        case .calligraphy: "Calligraphy"
        }
    }
}

/// What the note looks like on its way to the canvas.
enum BrushBody: String, CaseIterable, Identifiable {
    /// A broad silk ribbon of light.
    case ribbon
    /// A real paintbrush, loaded with the note's colour, trailing a thin line of wet paint.
    case paintbrush
    /// A glossy drop of liquid paint that stretches with its speed.
    case liquid
    /// A single fine thread of paint that whips through the air.
    case thread

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ribbon: "Ribbon"
        case .paintbrush: "Paintbrush"
        case .liquid: "Liquid"
        case .thread: "Thread"
        }
    }
}

/// A strip of triangles rebuilt every frame along a path: the body of a flight.
@MainActor
final class RibbonMesh {
    let entity: ModelEntity
    private let mesh: LowLevelMesh
    private let count: Int
    private var partsSet = false

    private struct Vertex { var x, y, z, u, v: Float }

    init?(segments: Int, material: any RealityKit.Material) {
        count = segments
        var descriptor = LowLevelMesh.Descriptor()
        descriptor.vertexCapacity = segments * 2
        descriptor.indexCapacity = (segments - 1) * 12
        descriptor.vertexAttributes = [
            .init(semantic: .position, format: .float3, offset: 0),
            .init(semantic: .uv0, format: .float2, offset: 12),
        ]
        descriptor.vertexLayouts = [.init(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)]
        descriptor.indexType = .uint32
        guard let mesh = try? LowLevelMesh(descriptor: descriptor) else { return nil }
        self.mesh = mesh
        // Both faces, since a ribbon twists and we see it from both sides.
        mesh.withUnsafeMutableIndices { raw in
            let indices = raw.bindMemory(to: UInt32.self)
            var k = 0
            for i in 0..<(segments - 1) {
                let l0 = UInt32(i * 2), r0 = l0 + 1, l1 = l0 + 2, r1 = l0 + 3
                for index in [l0, r0, l1, r0, r1, l1, l0, l1, r0, r0, l1, r1] {
                    indices[k] = index; k += 1
                }
            }
        }
        guard let resource = try? MeshResource(from: mesh) else { return nil }
        entity = ModelEntity(mesh: resource, materials: [material])
    }

    /// `centres`, `sides` (unit) and `widths` are in the entity's parent space, tail first.
    func update(centres: [SIMD3<Float>], sides: [SIMD3<Float>], widths: [Float]) {
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let vertices = raw.bindMemory(to: Vertex.self)
            for i in 0..<count {
                let u = Float(i) / Float(count - 1)
                let half = sides[i] * widths[i] / 2
                let l = centres[i] - half, r = centres[i] + half
                vertices[i * 2] = Vertex(x: l.x, y: l.y, z: l.z, u: u, v: 0)
                vertices[i * 2 + 1] = Vertex(x: r.x, y: r.y, z: r.z, u: u, v: 1)
                lo = simd_min(lo, simd_min(l, r)); hi = simd_max(hi, simd_max(l, r))
            }
        }
        // Setting the parts is costly: do it once, with bounds roomy enough for any flight.
        if !partsSet {
            mesh.parts.replaceAll([LowLevelMesh.Part(indexCount: (count - 1) * 12, topology: .triangle,
                                                     bounds: BoundingBox(min: [-20, -20, -20], max: [20, 20, 20]))])
            partsSet = true
        }
        _ = (lo, hi)
    }

    // MARK: Textures

    /// Paint ribbon: fades in from the tail, soft at the edges, with bristle streaks and a glossy
    /// highlight running along it so it reads as a thick, wet stroke rather than a flat band.
    static let paintTexture: TextureResource? = makeTexture { u, v, row in
        let tail = smooth(0, 0.4, u)
        let edge = smooth(0, 0.16, v) * smooth(0, 0.16, 1 - v)
        let sheen = 0.25 * exp(-pow((v - 0.32) / 0.06, 2))
        let tone = min(1, row + sheen + 0.35 * smooth(0.85, 1, u))
        return (tone, tail * edge)
    }

    /// Glow ribbon: a wide soft haze around the paint.
    static let glowTexture: TextureResource? = makeTexture { u, v, _ in
        let d = (v - 0.5) * 2
        return (1, smooth(0, 0.5, u) * exp(-d * d * 3.2) * 0.55)
    }

    private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func makeTexture(_ f: (Float, Float, Float) -> (Float, Float)) -> TextureResource? {
        let w = 256, h = 64
        var rows = [Float](repeating: 1, count: h)
        var rng = SystemRandomNumberGenerator()
        for j in 0..<h { rows[j] = Float.random(in: 0.7...1, using: &rng) }
        // Soften the streaks so they read as silk, not stripes.
        for _ in 0..<3 {
            var next = rows
            for j in 1..<(h - 1) { next[j] = (rows[j - 1] + rows[j] * 2 + rows[j + 1]) / 4 }
            rows = next
        }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for j in 0..<h {
            for i in 0..<w {
                let (tone, alpha) = f(Float(i) / Float(w - 1), Float(j) / Float(h - 1), rows[j])
                let a = min(max(alpha, 0), 1), t = min(max(tone, 0), 1)
                let k = (j * w + i) * 4
                pixels[k] = UInt8(t * a * 255); pixels[k + 1] = pixels[k]; pixels[k + 2] = pixels[k]
                pixels[k + 3] = UInt8(a * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return try? TextureResource.generate(from: image, options: .init(semantic: .color))
    }
}

/// One note's journey: out of its column of light, through the air and across the canvas.
@MainActor
final class RibbonFlight {
    struct Setup {
        var style: FlightStyle
        var body: BrushBody
        var accent: Accent
        var colour: UIColor
        /// The note's paint, unbrightened.
        var paint: UIColor
        var glow: UIColor
        /// World space.
        var pillarBase: SIMD3<Float>
        var pillarTop: SIMD3<Float>
        var keyRight: SIMD3<Float>
        var keyWidth: Float
        /// Groups of strokes to lay down, in canvas-local positions (z on the surface), in order.
        var stops: [(point: SIMD3<Float>, strokes: [PlannedStroke])]
        var strokeWidth: Float
    }

    let entity = Entity()
    let scoreIndex: Int
    let paints: Bool
    private let setup: Setup
    private let core: RibbonMesh?
    private let haze: RibbonMesh?
    private let head = ModelEntity()
    private let sparkle = Entity()
    private var ghost: RibbonMesh?
    private var paintMaterial = UnlitMaterial()
    private var tintDone = false
    private var lastTint: Float = -1
    /// The paintbrush or drop at the head, if this body has one.
    private let tool = Entity()
    private let segments = 48
    private var length: Float          // seconds of path the ribbon covers
    private let climb: Float           // speed out of the pillar, m/s
    static let climbSpeed: Float = 0.55
    /// Seconds the bar takes to feed fully into the thread.
    let feedTime: Float
    /// Seconds of path the thread covers: at least the bar's whole length.
    private var trail: Float = 0
    private let airTime: Float
    private let skimTime: Float
    private let exitTime: Float = 0.55
    private var s: Float = 0
    private var stopIndex = 0
    private(set) var landed = false
    private(set) var finished = false
    private var touchedDown = false

    var onPaint: ([PlannedStroke]) -> Void = { _ in }
    var onTouch: (SIMD3<Float>) -> Void = { _ in }

    private weak var canvas: Entity?
    private var stopLengths: [Float] = []
    private var skimPath: [SIMD3<Float>] = []

    init(scoreIndex: Int, paints: Bool, setup: Setup, canvas: Entity, glowMaterial: any RealityKit.Material) {
        self.scoreIndex = scoreIndex
        self.paints = paints
        self.setup = setup
        self.canvas = canvas
        let height = max(simd_distance(setup.pillarBase, setup.pillarTop), 0.02)
        switch setup.style {
        case .ribbon: length = 0.42
        case .comet: length = 0.55
        case .calligraphy: length = 0.36
        }
        switch setup.body {
        case .ribbon: break
        case .paintbrush: length *= 0.9
        case .liquid: length = 0.2
        case .thread: length *= 1.7
        }
        // The bar feeds into the thread from its top at a steady pace, so a long bar makes a
        // long thread and is drawn off gradually rather than all at once.
        climb = Self.climbSpeed
        feedTime = height / climb
        trail = max(length, feedTime)
        let target = canvas.convert(position: setup.stops.first?.point ?? .zero, to: nil)
        airTime = 1.05 + simd_distance(setup.pillarTop, target) * 0.42 + (setup.style == .ribbon ? 0.3 : 0)
        // Long enough to see the brush actually working the paint on.
        skimTime = min(max(0.7 + Float(setup.stops.count) * 0.05, 1.0), 1.8)

        var paint = UnlitMaterial()
        paint.color = .init(tint: setup.body == .ribbon || setup.body == .thread ? setup.colour : setup.paint,
                             texture: RibbonMesh.paintTexture.map { .init($0) })
        paint.blending = .transparent(opacity: .init(floatLiteral: 1))
        paint.writesDepth = false
        paintMaterial = paint
        core = RibbonMesh(segments: segments, material: paint)
        var hazeMaterial = UnlitMaterial()
        hazeMaterial.color = .init(tint: setup.glow, texture: RibbonMesh.glowTexture.map { .init($0) })
        hazeMaterial.blending = .transparent(opacity: 0.8)
        hazeMaterial.writesDepth = false
        haze = RibbonMesh(segments: segments, material: hazeMaterial)
        if let haze, setup.body == .ribbon { entity.addChild(haze.entity) }
        if let core { entity.addChild(core.entity) }

        // A bright bead of light leading the ribbon.
        head.model = ModelComponent(mesh: .generatePlane(width: 1, height: 1), materials: [glowMaterial])
        head.components.set(BillboardComponent())
        head.scale = SIMD3(repeating: 0.05)
        entity.addChild(head)
        if let trail = setup.accent.trail(setup.colour) { sparkle.components.set(trail) }
        if setup.accent == .ghost {
            var ghostMaterial = UnlitMaterial()
            ghostMaterial.color = .init(tint: setup.glow, texture: RibbonMesh.glowTexture.map { .init($0) })
            ghostMaterial.blending = .transparent(opacity: .init(floatLiteral: 0.45))
            ghostMaterial.writesDepth = false
            ghost = RibbonMesh(segments: segments * 2, material: ghostMaterial)
            if let ghost { entity.addChild(ghost.entity) }
        }
        head.isEnabled = setup.accent == .ghost && setup.body == .ribbon
        switch setup.body {
        case .paintbrush:
            tool.addChild(Self.makePaintbrush(paint: setup.paint))
            entity.addChild(tool)
        case .liquid:
            // The leading drop: glossy paint with a highlight.
            var drop = UnlitMaterial(color: setup.paint)
            drop.blending = .transparent(opacity: .init(floatLiteral: 1))
            let ball = ModelEntity(mesh: .generateSphere(radius: 1), materials: [drop])
            tool.addChild(ball)
            let shine = ModelEntity(mesh: .generateSphere(radius: 0.32),
                                    materials: [UnlitMaterial(color: Effects.bright(setup.paint, 0.55))])
            shine.position = [-0.35, 0.45, 0.6]
            tool.addChild(shine)
            entity.addChild(tool)
        default: break
        }
        entity.addChild(sparkle)

        // A brush hand doesn't zigzag: ease the path through the stops (paint still lands on them).
        var path = setup.stops.map(\.point)
        if path.count > 2 {
            for _ in 0..<2 {
                var next = path
                for i in 1..<(path.count - 1) { next[i] = path[i - 1] * 0.25 + path[i] * 0.5 + path[i + 1] * 0.25 }
                path = next
            }
        }
        skimPath = path
        refreshCanvasPose()
        // Arc length along the stops, so the skim moves at an even pace.
        var total: Float = 0
        stopLengths = [0]
        for i in 1..<max(setup.stops.count, 1) {
            total += simd_distance(path[i - 1], path[i])
            stopLengths.append(total)
        }
    }

    // MARK: Path

    /// The canvas's pose and the skim path in world space, worked out once per frame rather
    /// than asking RealityKit to convert every sample.
    private var canvasMatrix = matrix_identity_float4x4
    private var normal: SIMD3<Float> = [0, 0, 1]
    private var worldSkim: [SIMD3<Float>] = []

    private func refreshCanvasPose() {
        guard let canvas else { return }
        canvasMatrix = canvas.transformMatrix(relativeTo: nil)
        let z = canvasMatrix.columns.2
        normal = simd_normalize(SIMD3(z.x, z.y, z.z))
        worldSkim = skimPath.map(world)
    }

    private func world(_ local: SIMD3<Float>) -> SIMD3<Float> {
        let p = canvasMatrix * SIMD4(local, 1)
        return SIMD3(p.x, p.y, p.z)
    }

    private func stopPoint(_ i: Int) -> SIMD3<Float> {
        worldSkim.isEmpty ? world(.zero) : worldSkim[min(max(i, 0), worldSkim.count - 1)]
    }

    /// Where the head of the ribbon is `t` seconds after the key was let go.
    private func position(_ t: Float) -> SIMD3<Float> {
        // Along the pillar, which leans back from the key rather than standing straight up.
        let pillar = setup.pillarTop - setup.pillarBase
        let up = simd_length(pillar) > 1e-4 ? simd_normalize(pillar) : SIMD3<Float>(0, 1, 0)
        if t <= 0 {
            // Still inside the column of light: the ribbon is the pillar, peeling up from its top.
            let height = simd_distance(setup.pillarBase, setup.pillarTop)
            return setup.pillarTop + up * max(t * climb, -height)
        }
        let n = normal
        let landing = stopPoint(0)
        if t < airTime {
            let u = t / airTime
            let p0 = setup.pillarTop
            let p1 = p0 + up * (climb * airTime / 3)
            let p3 = landing
            let p2 = landing + n * 0.32 + up * 0.05
            let a = 1 - u
            let w0: Float = a * a * a, w1: Float = 3 * a * a * u, w2: Float = 3 * a * u * u, w3: Float = u * u * u
            var base = p0 * w0
            base += p1 * w1
            base += p2 * w2
            base += p3 * w3
            return base + flourish(u, from: p0, to: p3, n: n)
        }
        let skim = t - airTime
        if skim < skimTime {
            return skimPoint(skim / skimTime)
        }
        // Lift away from the canvas and fade.
        let e = (skim - skimTime)
        let last = stopPoint(setup.stops.count - 1)
        let prev = stopPoint(setup.stops.count - 2)
        let along = simd_length(last - prev) > 1e-5 ? simd_normalize(last - prev) : SIMD3<Float>(1, 0, 0)
        let lift: Float = e * e * 0.9 + e * 0.05
        var out = last + along * (e * 0.25)
        out += n * lift
        out += up * (e * 0.12)
        return out
    }

    /// The style's signature shape, layered on the plain arc. Zero at both ends.
    private func flourish(_ u: Float, from p0: SIMD3<Float>, to p3: SIMD3<Float>, n: SIMD3<Float>) -> SIMD3<Float> {
        let up = SIMD3<Float>(0, 1, 0)
        var travel = p3 - p0
        travel.y = 0
        let forward = simd_length(travel) > 1e-4 ? simd_normalize(travel) : -n
        let side = simd_normalize(simd_cross(forward, up))
        let envelope = sin(Float.pi * u)
        switch setup.style {
        case .ribbon:
            // One big loop-the-loop, back over itself in a vertical circle.
            let w = smooth(0.18, 0.62, u)
            let r: Float = 0.17
            let angle = 2 * Float.pi * w
            return r * (-sin(angle) * side + (1 - cos(angle)) * up) - forward * 0.06 * sin(2 * Float.pi * u) * envelope
        case .comet:
            // A corkscrew around the path, tight at both ends.
            let turns: Float = 3.5
            let angle = 2 * Float.pi * turns * u
            let r = 0.075 * pow(envelope, 0.8)
            return r * (cos(angle) * side + sin(angle) * up)
        case .calligraphy:
            // A lazy S through the air, with a little hitch at the top.
            return side * 0.2 * sin(2 * Float.pi * u) * envelope + up * 0.07 * sin(3 * Float.pi * u) * envelope
        }
    }

    private func skimPoint(_ q: Float) -> SIMD3<Float> {
        let count = setup.stops.count
        guard count > 1, let total = stopLengths.last, total > 1e-5 else { return stopPoint(0) }
        let d = q * total
        var i = 0
        while i < count - 2, stopLengths[i + 1] < d { i += 1 }
        let span = max(stopLengths[i + 1] - stopLengths[i], 1e-5)
        let f = min(max((d - stopLengths[i]) / span, 0), 1)
        // Catmull-Rom between stops, for a fluid hand.
        let p0 = stopPoint(i - 1), p1 = stopPoint(i), p2 = stopPoint(i + 1), p3 = stopPoint(i + 2)
        let f2 = f * f, f3 = f2 * f
        let a: SIMD3<Float> = 2 * p1
        let b: SIMD3<Float> = (p2 - p0) * f
        var c: SIMD3<Float> = 2 * p0 - 5 * p1
        c += 4 * p2 - p3
        c *= f2
        var e: SIMD3<Float> = 3 * p1 - p0
        e += p3 - 3 * p2
        e *= f3
        return 0.5 * (a + b + c + e)
    }

    /// Which way the ribbon's width lies at time `t`.
    private func side(_ t: Float, tangent: SIMD3<Float>) -> SIMD3<Float> {
        let n = normal
        let up = SIMD3<Float>(0, 1, 0)
        if t <= 0 { return setup.keyRight }
        var air = simd_cross(tangent, up)
        if simd_length(air) < 1e-3 { air = setup.keyRight }
        air = simd_normalize(air)
        let u = min(t / airTime, 1)
        let twist: Float
        switch setup.style {
        case .ribbon: twist = 1.1 * sin(2 * Float.pi * u)
        case .comet: twist = 2 * Float.pi * 2 * u
        case .calligraphy: twist = 0.9 * sin(3 * Float.pi * u)
        }
        air = simd_act(simd_quatf(angle: twist, axis: tangent), air)
        // Peel off flat like the pillar's face, then settle flat onto the canvas.
        let start = smooth(0, 0.22, t)
        var s = simd_normalize(mix(setup.keyRight, air, t: start))
        var flat = simd_cross(n, tangent)
        if simd_length(flat) > 1e-3 {
            flat = simd_normalize(flat)
            if simd_dot(flat, s) < 0 { flat = -flat }
            s = simd_normalize(mix(s, flat, t: smooth(airTime - 0.35, airTime, t)))
        }
        return s
    }

    private func width(_ t: Float, along q: Float, tangent: SIMD3<Float>) -> Float {
        // While the bar is still feeding it, the tail is joined to the bar at the bar's width;
        // once it lets go the tail tapers off.
        let letGo = smooth(0, 0.3, s - feedTime)
        let tail = 1 - letGo + letGo * smooth(0, 0.3, q)
        let body = tail * (1 - 0.55 * smooth(0.86, 1, q))
        let barWidth = setup.keyWidth * 0.35
        if t <= 0 { return barWidth }
        let u = min(t / airTime, 1)
        var w: Float
        switch setup.style {
        case .ribbon: w = 0.03 + 0.012 * sin(Float.pi * u)
        case .comet: w = 0.014
        case .calligraphy:
            // A broad nib held at 40°: wide on the downstrokes, a hairline across.
            let nib = simd_normalize(SIMD3<Float>(1, 1, 0))
            w = 0.006 + 0.04 * abs(simd_cross(tangent, nib).z + simd_cross(tangent, nib).x * 0.3)
        }
        switch setup.body {
        case .ribbon: break
        case .paintbrush: w = 0.0035
        case .thread: w = 0.009 + 0.003 * sin(t * 7)
        case .liquid: w = 0.02 * pow(q, 1.4)
        }
        let start = smooth(0, 0.35, t)
        w = barWidth * (1 - start) + w * start
        let onCanvas = smooth(airTime - 0.3, airTime, t)
        w = w * (1 - onCanvas) + min(setup.strokeWidth, setup.body == .ribbon ? 1 : 0.008) * onCanvas
        // Once it's on the canvas it becomes the paint: only the bit at the head is still "brush".
        if t > airTime { w *= 1 - smooth(0.04, 0.3, s - t) }
        let fade = 1 - smooth(airTime + skimTime, airTime + skimTime + exitTime, t)
        let shape = setup.body == .liquid ? 1 : body
        return w * shape * fade
    }

    // MARK: Per frame

    func update(deltaTime dt: Float) {
        s += dt
        refreshCanvasPose()
        let totalTime = airTime + skimTime + exitTime + trail
        let (centres, sides, widths, times) = sample(count: segments, span: trail)
        updateTint()
        // The glow belongs to the flight; it's gone by the time the ribbon touches the canvas.
        if setup.body == .ribbon, let haze {
            let hazeWidths = zip(widths, times).map { w, t in
                w * (setup.style == .comet ? 4.5 : 2.6) * (1 - smooth(airTime - 0.45, airTime - 0.1, t))
            }
            haze.update(centres: centres.map { $0 - normal * 0.001 }, sides: sides, widths: hazeWidths)
        }
        if let ghost {
            // The long exposure: a fainter, thinner copy that remembers four times as much of the path.
            let (g, gs, gw, _) = sample(count: segments * 2, span: length * 4)
            ghost.update(centres: g.map { $0 - normal * 0.002 }, sides: gs, widths: gw.map { $0 * 0.7 })
            let fadeStart = airTime + skimTime
            ghost.entity.components.set(OpacityComponent(opacity: 1 - smooth(fadeStart, fadeStart + 1.6, s)))
        }
        _ = totalTime
        core?.update(centres: centres, sides: sides, widths: widths)

        let tip = centres[segments - 1]
        head.position = tip
        let bead = (setup.style == .comet ? 0.045 : 0.028) * (1 - smooth(airTime + skimTime, airTime + skimTime + exitTime * 0.6, s))
        head.scale = SIMD3(repeating: max(bead, 0.0001) * (1 + 0.15 * sin(s * 30)))
        sparkle.position = tip
        if !tool.children.isEmpty { poseTool(tip: tip) }

        if s >= airTime, !touchedDown {
            touchedDown = true
            onTouch(tip)
        }
        // Lay down each group of strokes as the head passes over it.
        if s >= airTime, s <= airTime + skimTime + 0.05 {
            let q = min((s - airTime) / skimTime, 1)
            let reached = (stopLengths.last ?? 0) * q
            while stopIndex < setup.stops.count, stopLengths[stopIndex] <= reached + 1e-5 {
                onPaint(setup.stops[stopIndex].strokes)
                stopIndex += 1
            }
        }
        if s > airTime + skimTime, !landed {
            while stopIndex < setup.stops.count { onPaint(setup.stops[stopIndex].strokes); stopIndex += 1 }
            landed = true
            sparkle.components[ParticleEmitterComponent.self]?.isEmitting = false
        }
        if s > totalTime + (ghost == nil ? 0.8 : 1.8) { finished = true }
    }

    /// Hold the brush (or drop) at the head: tip first through the air, then tilted back onto the
    /// canvas the way a painter holds it, and gone as it lifts away.
    private func poseTool(tip: SIMD3<Float>) {
        let eps: Float = 0.01
        var tangent = position(s) - position(s - eps)
        let speed = simd_length(tangent) / eps
        tangent = simd_length(tangent) > 1e-6 ? simd_normalize(tangent) : [0, 1, 0]
        let n = normal
        let grow = smooth(0, 0.25, s)
        let gone = 1 - smooth(airTime + skimTime, airTime + skimTime + exitTime * 0.7, s)
        tool.position = tip
        switch setup.body {
        case .paintbrush:
            let onCanvas = smooth(airTime - 0.35, airTime, s)
            var axis = -tangent * (1 - onCanvas) + simd_normalize(n * 0.8 - tangent * 0.6) * onCanvas
            axis = simd_length(axis) > 1e-4 ? simd_normalize(axis) : [0, 1, 0]
            tool.orientation = simd_quatf(from: [0, 1, 0], to: axis)
            tool.scale = SIMD3(repeating: max(grow * gone, 0.001))
        case .liquid:
            // Stretch along the motion, squash across it.
            let stretch = 1 + min(speed * 0.35, 1.6)
            tool.orientation = simd_quatf(from: [0, 1, 0], to: tangent)
            let r: Float = 0.0105 * max(grow * gone, 0.01)
            tool.scale = [r / sqrt(stretch), r * stretch, r / sqrt(stretch)]
        default: break
        }
    }

    /// A round sable brush: lacquered handle, nickel ferrule, and a tuft loaded with paint. The tip
    /// is at the origin and the handle runs up +y.
    static func makePaintbrush(paint: UIColor) -> Entity {
        let brush = Entity()
        let tuft = ModelEntity(mesh: .generateCone(height: 0.026, radius: 0.0048),
                               materials: [UnlitMaterial(color: paint)])
        tuft.position = [0, 0.013, 0]
        let belly = ModelEntity(mesh: .generateSphere(radius: 0.0052), materials: [UnlitMaterial(color: paint)])
        belly.position = [0, 0.02, 0]
        belly.scale = [1, 1.4, 1]
        let ferrule = ModelEntity(mesh: .generateCylinder(height: 0.016, radius: 0.0046),
                                  materials: [UnlitMaterial(color: UIColor(white: 0.72, alpha: 1))])
        ferrule.position = [0, 0.034, 0]
        let band = ModelEntity(mesh: .generateCylinder(height: 0.0015, radius: 0.0048),
                               materials: [UnlitMaterial(color: UIColor(white: 0.92, alpha: 1))])
        band.position = [0, 0.041, 0]
        let handle = ModelEntity(mesh: .generateCylinder(height: 0.12, radius: 0.0036),
                                 materials: [UnlitMaterial(color: UIColor(red: 0.42, green: 0.07, blue: 0.06, alpha: 1))])
        handle.position = [0, 0.102, 0]
        let end = ModelEntity(mesh: .generateSphere(radius: 0.0036),
                              materials: [UnlitMaterial(color: UIColor(red: 0.42, green: 0.07, blue: 0.06, alpha: 1))])
        end.position = [0, 0.162, 0]
        // The cone points up by default; turn it so the tuft narrows to the tip.
        tuft.orientation = simd_quatf(angle: .pi, axis: [1, 0, 0])
        for part in [tuft, belly, ferrule, band, handle, end] { brush.addChild(part) }
        return brush
    }

    /// Leave the key in the column's own glowing colour and settle gently into the paint colour on
    /// the way up, rather than switching the moment the key is let go.
    private func updateTint() {
        guard !tintDone, let core else { return }
        let x = min(max(s / (airTime * 0.85), 0), 1)
        // A new material each frame is wasteful; 20 steps a second is plenty for a slow ease.
        guard s - lastTint > 0.05 || x >= 1 else { return }
        lastTint = s
        let k = 1 - pow(1 - x, 3)
        let end = setup.body == .ribbon || setup.body == .thread ? setup.colour : setup.paint
        let start = Effects.bright(setup.glow, 0.55)
        var r0: CGFloat = 0, g0: CGFloat = 0, b0: CGFloat = 0, a0: CGFloat = 0
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        start.getRed(&r0, green: &g0, blue: &b0, alpha: &a0)
        end.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        let t = CGFloat(k)
        let tint = UIColor(red: r0 + (r1 - r0) * t, green: g0 + (g1 - g0) * t, blue: b0 + (b1 - b0) * t, alpha: 1)
        paintMaterial.color = .init(tint: tint, texture: RibbonMesh.paintTexture.map { .init($0) })
        core.entity.model?.materials = [paintMaterial]
        if x >= 1 { tintDone = true }
    }

    private func sample(count: Int, span: Float) -> ([SIMD3<Float>], [SIMD3<Float>], [Float], [Float]) {
        var centres = [SIMD3<Float>](repeating: .zero, count: count)
        var sides = centres
        var widths = [Float](repeating: 0, count: count)
        var times = widths
        // One path position per sample plus one either side; tangents come from the neighbours.
        let step = span / Float(count - 1)
        var points = [SIMD3<Float>](repeating: .zero, count: count + 2)
        for j in 0..<(count + 2) {
            let q = Float(j - 1) / Float(count - 1)
            points[j] = position(max(s - span * (1 - q), -step))
        }
        for i in 0..<count {
            let q = Float(i) / Float(count - 1)
            let t = max(s - span * (1 - q), 0)
            var tangent = points[i + 2] - points[i]
            tangent = simd_length(tangent) > 1e-6 ? simd_normalize(tangent) : [0, 1, 0]
            centres[i] = points[i + 1]
            times[i] = t
            sides[i] = side(t, tangent: tangent)
            widths[i] = width(t, along: q, tangent: tangent)
        }
        // Keep the ribbon from flipping over between neighbouring samples, and smooth its turn.
        for i in 1..<count where simd_dot(sides[i], sides[i - 1]) < 0 { sides[i] = -sides[i] }
        for _ in 0..<2 {
            var smoothed = sides
            for i in 1..<(count - 1) {
                let v = sides[i - 1] * 0.25 + sides[i] * 0.5 + sides[i + 1] * 0.25
                if simd_length(v) > 1e-4 { smoothed[i] = simd_normalize(v) }
            }
            sides = smoothed
        }
        // Lift it a hair off the canvas while it lies on it.
        let n = normal
        for i in 0..<count where s - span * (1 - Float(i) / Float(count - 1)) > airTime - 0.05 {
            centres[i] += n * 0.004
        }
        return (centres, sides, widths, times)
    }

    private func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, t: Float) -> SIMD3<Float> { a + (b - a) * t }
}

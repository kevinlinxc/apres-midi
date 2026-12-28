import RealityKit
import UIKit

/// Everything that only exists in the dark room: a piano drawn exactly over the real one (the
/// headset can't keep just the real piano visible, so we stand in for it), and slow motes of
/// light drifting in the black.
@MainActor
final class DarkRoom {
    /// Lives in keyboard space.
    let piano = Entity()
    /// Lives in world space.
    let ambience = Entity()

    private var keys: [UInt8: ModelEntity] = [:]
    private var glows: [UInt8: ModelEntity] = [:]
    private var lit: [UInt8: Float] = [:]
    private var colours: [UInt8: UIColor] = [:]
    private var geometry: KeyboardGeometry?

    var isEnabled = false {
        didSet {
            piano.isEnabled = isEnabled
            ambience.isEnabled = isEnabled
        }
    }

    init() {
        piano.isEnabled = false
        ambience.isEnabled = false
        let motes = Entity()
        motes.components.set(Effects.motes())
        motes.position = [0, 1.4, -0.8]
        ambience.addChild(motes)
    }

    func rebuild(for geometry: KeyboardGeometry) {
        guard geometry != self.geometry else { return }
        self.geometry = geometry
        piano.children.removeAll()
        keys.removeAll(); glows.removeAll()

        // Moonlit keys: dim enough to keep the room dark, light enough that every key reads
        // against the black gaps and black keys, so you can see where to put your fingers.
        let whiteMaterial = UnlitMaterial(color: UIColor(red: 0.40, green: 0.41, blue: 0.47, alpha: 1))
        let blackMaterial = UnlitMaterial(color: UIColor(white: 0.015, alpha: 1))
        var edge = UnlitMaterial(color: UIColor(white: 1, alpha: 1))
        edge.blending = .transparent(opacity: 0.45)
        var blackEdge = UnlitMaterial(color: UIColor(red: 0.7, green: 0.75, blue: 0.9, alpha: 1))
        blackEdge.blending = .transparent(opacity: 0.4)
        // A small warm dot on every C (brighter on middle C) to find your place by.
        let marker = MeshResource.generateCylinder(height: 0.0006, radius: 1)
        var cMaterial = UnlitMaterial(color: UIColor(red: 1, green: 0.78, blue: 0.45, alpha: 1))
        cMaterial.blending = .transparent(opacity: 0.55)
        var middleCMaterial = UnlitMaterial(color: UIColor(red: 1, green: 0.84, blue: 0.55, alpha: 1))
        middleCMaterial.blending = .transparent(opacity: 0.95)
        let glowPlane = MeshResource.generatePlane(width: 1, depth: 1)

        for note in KeyboardGeometry.noteRange {
            let isBlack = KeyboardGeometry.isBlack(note)
            let width = geometry.keyWidth(note)
            let depth = isBlack ? geometry.blackKeyDepth : geometry.whiteKeyDepth
            let height: Float = isBlack ? 0.02 : 0.02
            let key = ModelEntity(mesh: .generateBox(width: width, height: height, depth: depth, cornerRadius: 0.0015),
                                  materials: [isBlack ? blackMaterial : whiteMaterial])
            key.position = [geometry.x(note), geometry.surfaceY(note) - height / 2, geometry.centerZ(note)]
            // A faint line along each key's front edge, so the keys read in the dark.
            let line = ModelEntity(mesh: .generateBox(width: width * 0.96, height: 0.0008, depth: 0.0012),
                                   materials: [isBlack ? blackEdge : edge])
            line.position = [0, height / 2 + 0.0004, depth / 2 - 0.001]
            key.addChild(line)
            if note % 12 == 0 {
                let dot = ModelEntity(mesh: marker, materials: [note == 60 ? middleCMaterial : cMaterial])
                let radius = width * (note == 60 ? 0.22 : 0.16)
                dot.scale = [radius, 1, radius]
                dot.position = [0, height / 2 + 0.0004, depth / 2 - width * 0.6]
                key.addChild(dot)
            }
            // The key's top, which lights up in the note's colour while you hold it.
            let glow = ModelEntity(mesh: glowPlane, materials: [UnlitMaterial(color: .white)])
            glow.scale = [width * 0.94, 1, depth * 0.97]
            glow.position = [0, height / 2 + 0.0006, 0]
            glow.components.set(OpacityComponent(opacity: 0))
            key.addChild(glow)
            piano.addChild(key)
            keys[note] = key
            glows[note] = glow
        }
        // A soft line of light along the front of the keyboard.
        var rim = UnlitMaterial(color: UIColor(red: 0.75, green: 0.82, blue: 1, alpha: 1))
        rim.blending = .transparent(opacity: 0.35)
        let front = ModelEntity(mesh: .generateBox(width: geometry.length, height: 0.0015, depth: 0.0015), materials: [rim])
        front.position = [geometry.centerX, -0.004, 0.002]
        piano.addChild(front)
    }

    func press(_ note: UInt8, colour: UIColor) {
        colours[note] = colour
        lit[note] = 1
        if var material = glows[note]?.model?.materials.first as? UnlitMaterial {
            material.color = .init(tint: colour)
            glows[note]?.model?.materials = [material]
        }
        keys[note]?.position.y = (geometry?.surfaceY(note) ?? 0) - 0.01 - 0.004
    }

    func release(_ note: UInt8) {
        keys[note]?.position.y = (geometry?.surfaceY(note) ?? 0) - 0.01
        if lit[note] != nil { lit[note] = 0.999 }
    }

    func update(deltaTime dt: Float) {
        for (note, value) in lit {
            // Held keys stay lit; released ones fade over half a second.
            let next = value >= 1 ? 1 : value - dt * 2
            if next <= 0 {
                lit[note] = nil
                glows[note]?.components.set(OpacityComponent(opacity: 0))
            } else {
                lit[note] = next
                glows[note]?.components.set(OpacityComponent(opacity: 0.85 * next))
            }
        }
    }
}

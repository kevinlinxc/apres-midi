import RealityKit
import UIKit

/// Thin outlines of all 88 keys, drawn on the key tops, to check the calibration lines up.
@MainActor
final class KeyGuides {
    let root = Entity()
    private var geometry: KeyboardGeometry?

    func rebuild(for geometry: KeyboardGeometry) {
        guard geometry != self.geometry else { return }
        self.geometry = geometry
        root.children.removeAll()
        let white = UnlitMaterial(color: UIColor.white.withAlphaComponent(0.25))
        let black = UnlitMaterial(color: UIColor.systemTeal.withAlphaComponent(0.5))
        var whiteMaterial = white
        whiteMaterial.blending = .transparent(opacity: 0.25)
        var blackMaterial = black
        blackMaterial.blending = .transparent(opacity: 0.5)

        for note in KeyboardGeometry.noteRange {
            let isBlack = KeyboardGeometry.isBlack(note)
            let depth = isBlack ? geometry.blackKeyDepth : geometry.whiteKeyDepth
            let mesh = MeshResource.generateBox(width: geometry.keyWidth(note), height: 0.001, depth: depth)
            let key = ModelEntity(mesh: mesh, materials: [isBlack ? blackMaterial : whiteMaterial])
            key.position = [geometry.x(note), geometry.surfaceY(note) + 0.002, geometry.centerZ(note)]
            root.addChild(key)
        }
        // Mark middle C so it's easy to check alignment.
        let marker = ModelEntity(mesh: .generateSphere(radius: 0.004), materials: [UnlitMaterial(color: .systemYellow)])
        marker.position = [geometry.x(60), 0.006, -0.01]
        root.addChild(marker)
    }
}

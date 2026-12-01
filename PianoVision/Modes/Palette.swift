import UIKit
import RealityKit

enum Palette {
    /// Soft notes are cool blue, loud notes are hot red.
    static func velocity(_ velocity: UInt8) -> UIColor {
        let t = CGFloat(min(max(Int(velocity), 1), 127)) / 127
        return UIColor(hue: 0.66 * (1 - t), saturation: 0.85, brightness: 0.65 + 0.35 * t, alpha: 1)
    }

    /// Pitch classes arranged around the circle of fifths, so related keys get related hues.
    static func pitchClass(_ note: UInt8, saturation: CGFloat = 0.7, brightness: CGFloat = 0.95) -> UIColor {
        let fifths = (Int(note) * 7) % 12
        return UIColor(hue: CGFloat(fifths) / 12, saturation: saturation, brightness: brightness, alpha: 1)
    }

    static func track(_ index: Int) -> UIColor {
        let colors: [UIColor] = [
            UIColor(red: 0.30, green: 0.62, blue: 1.00, alpha: 1),   // right hand / track 1
            UIColor(red: 0.35, green: 0.90, blue: 0.55, alpha: 1),   // left hand / track 2
            UIColor(red: 1.00, green: 0.70, blue: 0.30, alpha: 1),
            UIColor(red: 0.85, green: 0.45, blue: 1.00, alpha: 1),
        ]
        return colors[index % colors.count]
    }
}

/// Caches unlit materials by colour so hundreds of bars don't each allocate a material.
@MainActor
final class MaterialCache {
    private var cache: [String: UnlitMaterial] = [:]

    func unlit(_ color: UIColor, opacity: Float = 1) -> UnlitMaterial {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let key = String(format: "%.2f-%.2f-%.2f-%.2f", r, g, b, opacity)
        if let material = cache[key] { return material }
        var material = UnlitMaterial(color: color)
        if opacity < 1 { material.blending = .transparent(opacity: .init(floatLiteral: opacity)) }
        cache[key] = material
        return material
    }
}

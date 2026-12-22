import RealityKit
import UIKit

/// Particle effects and glow textures for the notes and strokes.
@MainActor
enum Effects {
    static let pillarTexture = makeVerticalGradient()
    static let glowTexture = makeRadialGlow()

    static func bright(_ colour: UIColor, _ amount: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        colour.getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: r + (1 - r) * amount, green: g + (1 - g) * amount, blue: b + (1 - b) * amount, alpha: 1)
    }

    /// Saturated, lifted version of a paint colour so it reads as light rather than paint.
    static func glowColour(_ colour: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        colour.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        return UIColor(hue: h, saturation: min(s * 1.8 + 0.15, 1), brightness: max(v, 0.85), alpha: 1)
    }

    /// A glowing material that fades out toward the top of a box.
    static func pillar(_ colour: UIColor, opacity: Float) -> UnlitMaterial {
        var material = UnlitMaterial()
        material.color = .init(tint: colour, texture: pillarTexture.map { .init($0) })
        material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        return material
    }

    static func glow(_ colour: UIColor, opacity: Float) -> UnlitMaterial {
        var material = UnlitMaterial()
        material.color = .init(tint: colour, texture: glowTexture.map { .init($0) })
        material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        return material
    }

    /// Sparks streaming up off a held key.
    static func keySparks(_ colour: UIColor, width: Float) -> ParticleEmitterComponent {
        var e = ParticleEmitterComponent()
        e.emitterShape = .box
        e.emitterShapeSize = [width, 0.002, width * 0.8]
        e.birthLocation = .volume
        e.emissionDirection = [0, 1, 0]
        e.speed = 0.16
        e.speedVariation = 0.08
        e.mainEmitter.birthRate = 70
        e.mainEmitter.lifeSpan = 1.6
        e.mainEmitter.lifeSpanVariation = 0.5
        e.mainEmitter.spreadingAngle = 0.25
        e.mainEmitter.size = 0.0035
        e.mainEmitter.sizeVariation = 0.0015
        e.mainEmitter.sizeMultiplierAtEndOfLifespan = 0.15
        e.mainEmitter.acceleration = [0, 0.04, 0]
        e.mainEmitter.noiseStrength = 0.06
        e.mainEmitter.noiseScale = 2
        e.mainEmitter.blendMode = .additive
        e.mainEmitter.opacityCurve = .quickFadeInOut
        e.mainEmitter.color = .evolving(start: .single(bright(colour, 0.5)), end: .single(colour.withAlphaComponent(0)))
        return e
    }

    /// The flash when a key goes down.
    static func strikeBurst(_ colour: UIColor) -> ParticleEmitterComponent {
        var e = ParticleEmitterComponent()
        e.emitterShape = .point
        e.emissionDirection = [0, 1, 0]
        e.speed = 0.38
        e.speedVariation = 0.15
        e.isEmitting = false
        e.burstCount = 60
        e.burstCountVariation = 15
        e.mainEmitter.spreadingAngle = 1.0
        e.mainEmitter.lifeSpan = 0.8
        e.mainEmitter.lifeSpanVariation = 0.3
        e.mainEmitter.size = 0.003
        e.mainEmitter.sizeVariation = 0.0015
        e.mainEmitter.sizeMultiplierAtEndOfLifespan = 0.1
        e.mainEmitter.acceleration = [0, -0.5, 0]
        e.mainEmitter.dampingFactor = 2
        e.mainEmitter.stretchFactor = 2
        e.mainEmitter.blendMode = .additive
        e.mainEmitter.color = .evolving(start: .single(bright(colour, 0.7)), end: .single(colour.withAlphaComponent(0)))
        return e
    }

    /// Glittering paint trail behind a flying brush stroke.
    static func trail(_ colour: UIColor) -> ParticleEmitterComponent {
        var e = ParticleEmitterComponent()
        e.emitterShape = .sphere
        e.emitterShapeSize = [0.02, 0.02, 0.02]
        e.speed = 0.02
        e.speedVariation = 0.02
        e.particlesInheritTransform = false
        e.mainEmitter.birthRate = 320
        e.mainEmitter.lifeSpan = 0.9
        e.mainEmitter.lifeSpanVariation = 0.3
        e.mainEmitter.spreadingAngle = .pi
        e.mainEmitter.size = 0.004
        e.mainEmitter.sizeVariation = 0.002
        e.mainEmitter.sizeMultiplierAtEndOfLifespan = 0.05
        e.mainEmitter.acceleration = [0, -0.08, 0]
        e.mainEmitter.noiseStrength = 0.03
        e.mainEmitter.blendMode = .additive
        e.mainEmitter.color = .evolving(start: .single(bright(colour, 0.45)), end: .single(colour.withAlphaComponent(0)))
        return e
    }

    /// Droplets of paint flicked off the canvas where a stroke lands.
    static func splash(_ colour: UIColor) -> ParticleEmitterComponent {
        var e = ParticleEmitterComponent()
        e.emitterShape = .point
        e.emissionDirection = [0, 0, 1]
        e.speed = 0.28
        e.speedVariation = 0.12
        e.isEmitting = false
        e.burstCount = 55
        e.burstCountVariation = 15
        e.mainEmitter.spreadingAngle = 1.25
        e.mainEmitter.lifeSpan = 0.9
        e.mainEmitter.lifeSpanVariation = 0.3
        e.mainEmitter.size = 0.005
        e.mainEmitter.sizeVariation = 0.003
        e.mainEmitter.sizeMultiplierAtEndOfLifespan = 0.3
        e.mainEmitter.acceleration = [0, -0.9, 0]
        e.mainEmitter.dampingFactor = 1.5
        e.mainEmitter.blendMode = .alpha
        e.mainEmitter.color = .evolving(start: .single(colour), end: .single(colour.withAlphaComponent(0)))
        return e
    }

    /// A sparkle flash on top of the splash.
    static func landingFlash(_ colour: UIColor) -> ParticleEmitterComponent {
        var e = splash(bright(colour, 0.6))
        e.burstCount = 30
        e.speed = 0.15
        e.mainEmitter.size = 0.0035
        e.mainEmitter.acceleration = [0, 0.05, 0]
        e.mainEmitter.lifeSpan = 0.6
        e.mainEmitter.blendMode = .additive
        return e
    }

    /// Slow motes of light hanging in the dark room.
    static func motes() -> ParticleEmitterComponent {
        var e = ParticleEmitterComponent()
        e.emitterShape = .box
        e.emitterShapeSize = [5, 2.6, 5]
        e.birthLocation = .volume
        e.speed = 0.01
        e.speedVariation = 0.01
        e.isEmitting = true
        e.burstCount = 500
        e.mainEmitter.birthRate = 45
        e.mainEmitter.lifeSpan = 12
        e.mainEmitter.lifeSpanVariation = 4
        e.mainEmitter.size = 0.0022
        e.mainEmitter.sizeVariation = 0.0014
        e.mainEmitter.noiseStrength = 0.02
        e.mainEmitter.noiseScale = 0.6
        e.mainEmitter.blendMode = .additive
        e.mainEmitter.opacityCurve = .gradualFadeInOut
        e.mainEmitter.color = .evolving(start: .random(a: UIColor(red: 0.6, green: 0.7, blue: 1, alpha: 0.5),
                                                       b: UIColor(red: 1, green: 0.85, blue: 0.6, alpha: 0.5)),
                                        end: .single(UIColor(red: 0.5, green: 0.6, blue: 1, alpha: 0.2)))
        return e
    }

    /// Gold sparkles rising off the whole canvas when the painting is finished.
    static func finale(width: Float, height: Float) -> ParticleEmitterComponent {
        var e = ParticleEmitterComponent()
        e.emitterShape = .plane
        e.emitterShapeSize = [width, 0, height]
        e.birthLocation = .surface
        e.emissionDirection = [0, 1, 0]
        e.speed = 0.08
        e.speedVariation = 0.06
        e.isEmitting = true
        e.burstCount = 1400
        e.mainEmitter.birthRate = 260
        e.mainEmitter.spreadingAngle = 0.9
        e.mainEmitter.lifeSpan = 2.6
        e.mainEmitter.lifeSpanVariation = 1.0
        e.mainEmitter.size = 0.005
        e.mainEmitter.sizeVariation = 0.003
        e.mainEmitter.sizeMultiplierAtEndOfLifespan = 0.1
        e.mainEmitter.noiseStrength = 0.08
        e.mainEmitter.acceleration = [0, 0, 0.03]
        e.mainEmitter.blendMode = .additive
        e.mainEmitter.opacityCurve = .gradualFadeInOut
        e.mainEmitter.color = .evolving(start: .random(a: UIColor(red: 1, green: 0.86, blue: 0.5, alpha: 1),
                                                       b: UIColor(red: 1, green: 0.97, blue: 0.85, alpha: 1)),
                                        end: .single(UIColor(red: 1, green: 0.7, blue: 0.3, alpha: 0)))
        return e
    }

    // MARK: Textures

    private static func makeVerticalGradient() -> TextureResource? {
        let w = 4, h = 128
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: [UIColor(white: 1, alpha: 1).cgColor,
                                                 UIColor(white: 1, alpha: 0.75).cgColor,
                                                 UIColor(white: 1, alpha: 0).cgColor] as CFArray,
                                        locations: [0, 0.45, 1]) else { return nil }
        // CG's origin is bottom-left; texture v=0 is the top of the image, so bright at the bottom.
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: h), options: [])
        guard let image = ctx.makeImage() else { return nil }
        return try? TextureResource.generate(from: image, options: .init(semantic: .color))
    }

    private static func makeRadialGlow() -> TextureResource? {
        let s = 64
        guard let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: [UIColor(white: 1, alpha: 1).cgColor,
                                                 UIColor(white: 1, alpha: 0.35).cgColor,
                                                 UIColor(white: 1, alpha: 0).cgColor] as CFArray,
                                        locations: [0, 0.35, 1]) else { return nil }
        let c = CGPoint(x: s / 2, y: s / 2)
        ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(s) / 2, options: [])
        guard let image = ctx.makeImage() else { return nil }
        return try? TextureResource.generate(from: image, options: .init(semantic: .color))
    }
}

/// What's left in the air around the notes, in place of sparkles.
enum Accent: String, CaseIterable, Identifiable, Sendable {
    /// Flecks of wet paint flicked off the ribbon, falling as real paint would.
    case droplets
    /// Pigment blooming into the air like ink dropped in water.
    case mist
    /// No particles: the ribbon leaves a long, slowly fading afterimage, like a long-exposure photo of light.
    case ghost

    var id: String { rawValue }
    var title: String {
        switch self {
        case .droplets: "Droplets"
        case .mist: "Ink mist"
        case .ghost: "Afterimage"
        }
    }

    /// Follows the ribbon's head.
    @MainActor func trail(_ paint: UIColor) -> ParticleEmitterComponent? {
        switch self {
        case .droplets:
            var e = ParticleEmitterComponent()
            e.emitterShape = .sphere
            e.emitterShapeSize = [0.008, 0.008, 0.008]
            e.speed = 0.05
            e.speedVariation = 0.04
            e.particlesInheritTransform = false
            e.mainEmitter.birthRate = 45
            e.mainEmitter.lifeSpan = 1.1
            e.mainEmitter.lifeSpanVariation = 0.3
            e.mainEmitter.spreadingAngle = .pi
            e.mainEmitter.size = 0.0028
            e.mainEmitter.sizeVariation = 0.0016
            e.mainEmitter.sizeMultiplierAtEndOfLifespan = 0.7
            e.mainEmitter.acceleration = [0, -1.4, 0]
            e.mainEmitter.blendMode = .alpha
            e.mainEmitter.opacityCurve = .linearFadeOut
            e.mainEmitter.color = .evolving(start: .single(paint), end: .single(paint.withAlphaComponent(0.6)))
            return e
        case .mist:
            var e = ParticleEmitterComponent()
            e.emitterShape = .sphere
            e.emitterShapeSize = [0.01, 0.01, 0.01]
            e.speed = 0.012
            e.speedVariation = 0.01
            e.particlesInheritTransform = false
            e.mainEmitter.birthRate = 55
            e.mainEmitter.lifeSpan = 2.2
            e.mainEmitter.lifeSpanVariation = 0.6
            e.mainEmitter.spreadingAngle = .pi
            e.mainEmitter.size = 0.012
            e.mainEmitter.sizeVariation = 0.006
            e.mainEmitter.sizeMultiplierAtEndOfLifespan = 4.5
            e.mainEmitter.acceleration = [0, 0.015, 0]
            e.mainEmitter.noiseStrength = 0.02
            e.mainEmitter.noiseScale = 1.5
            e.mainEmitter.blendMode = .alpha
            e.mainEmitter.opacityCurve = .gradualFadeInOut
            e.mainEmitter.color = .evolving(start: .single(paint.withAlphaComponent(0.16)), end: .single(paint.withAlphaComponent(0)))
            return e
        case .ghost:
            return nil
        }
    }

    /// Rising off a held key.
    @MainActor func held(_ paint: UIColor, width: Float) -> ParticleEmitterComponent? {
        guard self == .mist else { return nil }
        var e = trail(paint)!
        e.emitterShape = .box
        e.emitterShapeSize = [width, 0.002, width]
        e.emissionDirection = [0, 1, 0]
        e.speed = 0.04
        e.mainEmitter.birthRate = 14
        e.mainEmitter.spreadingAngle = 0.4
        return e
    }

    /// Where the ribbon first touches the canvas.
    @MainActor func landing(_ paint: UIColor) -> ParticleEmitterComponent? {
        switch self {
        case .droplets:
            var e = Effects.splash(paint)
            e.burstCount = 26
            e.mainEmitter.size = 0.003
            return e
        case .mist:
            var e = trail(paint)!
            e.isEmitting = false
            e.burstCount = 18
            e.emissionDirection = [0, 0, 1]
            e.speed = 0.05
            e.mainEmitter.color = .evolving(start: .single(paint.withAlphaComponent(0.22)), end: .single(paint.withAlphaComponent(0)))
            return e
        case .ghost:
            return nil
        }
    }
}

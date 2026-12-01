import simd

/// "Play to calibrate": every time a key is pressed we record where the pressing fingertip was.
/// Because we know each key's position along the keyboard (in white-key widths), a straight-line
/// least-squares fit of fingertip position against key position gives us the keyboard's origin,
/// direction and key width, without the user having to reach both ends.
struct AutoCalibrator {
    struct Sample { let unit: Float; let position: SIMD3<Float> }
    struct Result { let low: SIMD3<Float>; let high: SIMD3<Float>; let rms: Float }

    private(set) var samples: [Sample] = []
    var minimumSamples = 8
    var minimumSpan: Float = 20      // white keys between the lowest and highest sampled key
    var maximumRMS: Float = 0.015    // metres

    var progress: Float {
        let countPart = min(Float(samples.count) / Float(minimumSamples), 1)
        return min(countPart, min(span / minimumSpan, 1))
    }

    var span: Float {
        guard let lo = samples.map(\.unit).min(), let hi = samples.map(\.unit).max() else { return 0 }
        return hi - lo
    }

    mutating func add(note: UInt8, fingertip: SIMD3<Float>) -> Result? {
        samples.append(Sample(unit: KeyboardGeometry.unitX(note), position: fingertip))
        guard samples.count >= minimumSamples, span >= minimumSpan else { return nil }

        // Fit, then drop the worst outlier while the fit is poor.
        while samples.count >= minimumSamples {
            guard let fit = Self.fit(samples) else { return nil }
            let residuals = samples.map { simd_distance(fit.origin + fit.direction * $0.unit, $0.position) }
            let rms = (residuals.map { $0 * $0 }.reduce(0, +) / Float(residuals.count)).squareRoot()
            if rms <= maximumRMS {
                return Result(low: fit.origin, high: fit.origin + fit.direction * KeyboardGeometry.whiteKeySpan, rms: rms)
            }
            guard let worst = residuals.indices.max(by: { residuals[$0] < residuals[$1] }),
                  residuals[worst] > maximumRMS * 2 else { return nil }
            samples.remove(at: worst)
        }
        return nil
    }

    private static func fit(_ samples: [Sample]) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        let n = Float(samples.count)
        let meanU = samples.map(\.unit).reduce(0, +) / n
        let meanP = samples.map(\.position).reduce(.zero, +) / n
        var numerator = SIMD3<Float>.zero
        var denominator: Float = 0
        for sample in samples {
            let du = sample.unit - meanU
            numerator += du * (sample.position - meanP)
            denominator += du * du
        }
        guard denominator > 0 else { return nil }
        let direction = numerator / denominator
        return (meanP - direction * meanU, direction)
    }
}

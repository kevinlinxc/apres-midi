import simd

/// "Play to calibrate": every time a key is pressed we record where the pressing fingertip was.
/// Because we know each key's position along the keyboard (in white-key widths), a straight-line
/// least-squares fit of fingertip position against key position gives us the keyboard's origin,
/// direction and key width, without the user having to reach both ends.
///
/// Every press is kept. Repeated presses of the same key are merged (per-axis median) so each
/// distinct note counts once, and the fit is redone from all of them whenever it's asked for.
/// Notes that land far off the line (wrong fingertip picked) are left out of that one fit only,
/// so they rejoin if later notes show they were right after all.
struct AutoCalibrator {
    struct Sample { let note: UInt8; let position: SIMD3<Float> }
    struct Result {
        let low: SIMD3<Float>
        let high: SIMD3<Float>
        let rms: Float
        let notesUsed: Int
        let notesSetAside: Int
    }

    private(set) var samples: [Sample] = []
    var minimumNotes = 4
    var minimumSpan: Float = 8         // white keys between the lowest and highest note used
    var outlierDistance: Float = 0.03  // metres off the fitted line before a note is set aside

    var distinctNotes: Int { Set(samples.map(\.note)).count }
    var lowestNote: UInt8? { samples.map(\.note).min() }
    var highestNote: UInt8? { samples.map(\.note).max() }

    mutating func add(note: UInt8, fingertip: SIMD3<Float>) {
        samples.append(Sample(note: note, position: fingertip))
    }

    /// Best fit through every distinct note played so far, or nil if there isn't enough spread yet.
    func fit() -> Result? {
        let points = Dictionary(grouping: samples, by: \.note).map { note, presses in
            (unit: KeyboardGeometry.unitX(note), position: Self.median(presses.map(\.position)))
        }
        guard points.count >= minimumNotes else { return nil }

        var used = points
        for _ in 0..<3 {
            guard Self.span(used) >= minimumSpan, let line = Self.line(through: used) else { return nil }
            // Judge every note (including ones set aside last pass) against the current line.
            let kept = points.filter { simd_distance(line.origin + line.direction * $0.unit, $0.position) <= outlierDistance }
            if kept.count == used.count || kept.count < minimumNotes || Self.span(kept) < minimumSpan { break }
            used = kept
        }
        guard Self.span(used) >= minimumSpan, let line = Self.line(through: used) else { return nil }
        let squared = used.map { simd_distance_squared(line.origin + line.direction * $0.unit, $0.position) }
        let rms = (squared.reduce(0, +) / Float(squared.count)).squareRoot()
        return Result(low: line.origin,
                      high: line.origin + line.direction * KeyboardGeometry.whiteKeySpan,
                      rms: rms, notesUsed: used.count, notesSetAside: points.count - used.count)
    }

    private static func span(_ points: [(unit: Float, position: SIMD3<Float>)]) -> Float {
        guard let lo = points.map(\.unit).min(), let hi = points.map(\.unit).max() else { return 0 }
        return hi - lo
    }

    private static func median(_ positions: [SIMD3<Float>]) -> SIMD3<Float> {
        func mid(_ values: [Float]) -> Float {
            let sorted = values.sorted()
            let n = sorted.count
            return n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2
        }
        return [mid(positions.map(\.x)), mid(positions.map(\.y)), mid(positions.map(\.z))]
    }

    private static func line(through points: [(unit: Float, position: SIMD3<Float>)]) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        let n = Float(points.count)
        let meanU = points.map(\.unit).reduce(0, +) / n
        let meanP = points.map(\.position).reduce(.zero, +) / n
        var numerator = SIMD3<Float>.zero
        var denominator: Float = 0
        for point in points {
            let du = point.unit - meanU
            numerator += du * (point.position - meanP)
            denominator += du * du
        }
        guard denominator > 0 else { return nil }
        let direction = numerator / denominator
        return (meanP - direction * meanU, direction)
    }
}

import Foundation
import simd

/// Paint by colour: every note in the song gets one of the painting's paint colours, and a run of
/// that colour's strokes to lay down when it's played. Low notes get the dark paints and high notes
/// the light ones, in proportion to how much of each colour the painting needs, so the painting is
/// finished exactly when the last note is played.
struct StrokeAssignment {
    let paletteIndex: Int
    let strokes: Range<Int>        // into that colour's stroke list
    let target: SIMD2<Float>       // centre of the patch on the planning canvas (pixels)
    let direction: SIMD2<Float>    // average brush direction, unit length
}

enum StrokePlanner {
    static func assign(notes: [ScoreNote], plan: PaintingPlan) -> [StrokeAssignment] {
        let colours = plan.palette.indices.filter { !plan.palette[$0].strokes.isEmpty }
        guard !notes.isEmpty, !colours.isEmpty else { return [] }
        // Pace the painting like a painter would: the broad block-in takes the opening of the piece
        // a few big strokes at a time, and the fine work speeds up toward the end. Each layer gets a
        // fixed share of the notes, split across its strokes. The block-in (layer 0) alone covers
        // the canvas several times over, so it gets the biggest share: given less, the canvas looked
        // finished a quarter of the way through.
        let layerShare: [Double] = [0.42, 0.2, 0.14, 0.12, 0.12]
        var layerCounts = [Int: Int]()
        for entry in plan.palette { for stroke in entry.strokes { layerCounts[stroke.layer, default: 0] += 1 } }
        func weight(_ stroke: PlannedStroke) -> Double {
            let share = stroke.layer < layerShare.count ? layerShare[stroke.layer] : layerShare.last!
            return share / Double(max(layerCounts[stroke.layer] ?? 1, 1))
        }
        // Cumulative weight through each colour's stroke list.
        let cumulative: [Int: [Double]] = Dictionary(uniqueKeysWithValues: colours.map { colour in
            var running = 0.0
            return (colour, [0] + plan.palette[colour].strokes.map { running += weight($0); return running })
        })
        let weights = colours.map { cumulative[$0]!.last! }
        let total = weights.reduce(0, +)

        // How many notes each colour gets: proportional to its strokes, at least one each.
        var counts = weights.map { max(1, Int(($0 / total * Double(notes.count)).rounded())) }
        while counts.reduce(0, +) > notes.count, let i = counts.indices.max(by: { counts[$0] < counts[$1] }), counts[i] > 1 {
            counts[i] -= 1
        }
        while counts.reduce(0, +) < notes.count, let i = counts.indices.max(by: { weights[$0] / Double(counts[$0]) < weights[$1] / Double(counts[$1]) }) {
            counts[i] += 1
        }

        // Lowest pitches take the darkest paint.
        let byPitch = notes.indices.sorted { (notes[$0].midi, notes[$0].time) < (notes[$1].midi, notes[$1].time) }
        var colourOfNote = [Int](repeating: colours.last!, count: notes.count)
        var cursor = 0
        for (slot, count) in counts.enumerated() {
            for index in byPitch[cursor..<min(cursor + count, byPitch.count)] { colourOfNote[index] = colours[slot] }
            cursor += count
        }

        // Within a colour, notes take its strokes in painting order (coarse to fine), in time order.
        var result = [StrokeAssignment?](repeating: nil, count: notes.count)
        for colour in colours {
            let noteIndices = notes.indices.filter { colourOfNote[$0] == colour }   // time order
            let strokes = plan.palette[colour].strokes
            guard !noteIndices.isEmpty else { continue }
            let sums = cumulative[colour]!
            let colourTotal = sums.last!
            // First stroke index whose cumulative weight reaches `w`.
            func index(at w: Double) -> Int {
                var lo = 0, hi = strokes.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if sums[mid + 1] <= w + 1e-12 { lo = mid + 1 } else { hi = mid }
                }
                return lo
            }
            // Ease in: early notes lay down a little paint each, later ones more, so the canvas
            // fills gradually and only looks complete near the end of the piece.
            func eased(_ t: Double) -> Double { pow(t, 1.4) }
            var lower = 0
            for (k, noteIndex) in noteIndices.enumerated() {
                let t = Double(k + 1) / Double(noteIndices.count)
                var upper = k == noteIndices.count - 1 ? strokes.count : index(at: colourTotal * eased(t))
                upper = min(max(upper, lower + 1), strokes.count)   // every note paints something
                let range = lower..<max(upper, lower)
                lower = range.upperBound
                var centre = SIMD2<Float>(repeating: 0)
                var direction = SIMD2<Float>(repeating: 0)
                for stroke in strokes[range] {
                    centre += stroke.points[0]
                    if let last = stroke.points.last, stroke.points.count > 1 {
                        var d = last - stroke.points[0]
                        if d.x < 0 { d = -d }
                        direction += d
                    }
                }
                let n = Float(max(range.count, 1))
                result[noteIndex] = StrokeAssignment(
                    paletteIndex: colour, strokes: range,
                    target: range.isEmpty ? plan.size / 2 : centre / n,
                    direction: length(direction) > 0.001 ? normalize(direction) : [1, 0])
            }
        }
        return result.map { $0 ?? StrokeAssignment(paletteIndex: colours[0], strokes: 0..<0, target: plan.size / 2, direction: [1, 0]) }
    }
}

import Foundation

/// Keeps track of where you are in the score. Normally it waits for every note of the current
/// chord. If you go back and replay a passage, or skip ahead, it notices from the last few notes
/// you played and jumps to that spot.
///
/// Underneath, it keeps a running probability of where you are in the whole piece (see `track`).
/// If that stays confident about a different spot for several notes in a row (say a look-alike
/// passage pulled the playhead back), the playhead is moved to where you really are, so one slip
/// can't leave it behind for good.
struct ScoreFollower {
    enum Result: Equatable {
        case matched(Int)      // a note of the chord we were waiting on
        case relocated(Int)    // matched after jumping to where you actually are
        case wrong
    }

    let score: Score
    private(set) var stepIndex = 0
    private(set) var pending: Set<Int>
    private var history: [UInt8] = []
    /// Chord the last matched note belonged to (-1 before the first).
    private var lastStep = -1
    /// Pitches in each chord.
    private let stepPitches: [Set<UInt8>]
    /// belief[0]: nothing played yet; belief[s + 1]: the last note you played was in chord s.
    private var belief: [Double]
    /// Where the belief has disagreed with the playhead, and for how many notes running.
    private var disagreement: (step: Int, count: Int)?

    /// How sure the running probability must be, and for how many notes in a row, before it
    /// overrules the playhead.
    static let correctionConfidence = 0.6
    static let correctionNotes = 3

    var isAtEnd: Bool { stepIndex >= score.steps.count }

    init(score: Score) {
        self.score = score
        pending = Set(score.steps.first?.noteIndices ?? [])
        stepPitches = score.steps.map { Set($0.noteIndices.map { score.notes[$0].midi }) }
        belief = [1] + [Double](repeating: 0, count: score.steps.count)
    }

    mutating func play(_ pitch: UInt8) -> Result {
        let previous = Array(history.suffix(4))
        history.append(pitch)
        if history.count > 12 { history.removeFirst(history.count - 12) }
        let likely = track(pitch)

        let result: Result
        if let match = pending.first(where: { score.notes[$0].midi == pitch }) {
            lastStep = stepIndex
            pending.remove(match)
            if pending.isEmpty { advance() }
            result = .matched(match)
        } else if let (step, match) = relocate(pitch, previous: previous) {
            moveTo(step, heard: [match])
            result = .relocated(match)
        } else {
            result = .wrong
        }
        return correctIfLost(pitch, likely: likely) ?? result
    }

    private mutating func moveTo(_ step: Int, heard: Set<Int>) {
        lastStep = step
        stepIndex = step
        pending = Set(score.steps[step].noteIndices).subtracting(heard)
        if pending.isEmpty { advance() }
    }

    /// Running probability of where you are, updated with each note: from wherever you were you
    /// most likely move on to the next chord, sometimes stay in the same one (another note of it),
    /// sometimes skip one, and very rarely end up anywhere at all. Notes that are in a chord make
    /// it far more likely; notes that aren't count as slips. Returns the likeliest chord and how
    /// likely it is.
    private mutating func track(_ pitch: UInt8) -> (step: Int, probability: Double)? {
        let n = belief.count
        guard n > 1 else { return nil }
        var next = [Double](repeating: 0.02 / Double(n), count: n)
        for i in 0..<n where belief[i] > 1e-12 {
            // Bigger chords keep you in place for more notes.
            let size = i > 0 ? Double(stepPitches[i - 1].count) : 1
            let stay = 0.9 * (size - 1) / size
            let move = 1 - stay - 0.03
            next[i] += stay * belief[i]
            if i + 1 < n { next[i + 1] += move * 0.85 * belief[i] }
            if i + 2 < n { next[i + 2] += move * 0.15 * belief[i] }
        }
        var total = 0.0
        var best = 0
        for i in 0..<n {
            next[i] *= (i > 0 && stepPitches[i - 1].contains(pitch)) ? 1 : 0.02
            total += next[i]
            if next[i] > next[best] { best = i }
        }
        guard total > 0 else { return nil }
        for i in 0..<n { next[i] /= total }
        belief = next
        return best > 0 ? (best - 1, belief[best]) : nil
    }

    /// If the running probability has been confidently somewhere else for several notes in a row
    /// (and moving along like someone playing, not hopping about), move the playhead there.
    private mutating func correctIfLost(_ pitch: UInt8, likely: (step: Int, probability: Double)?) -> Result? {
        guard let likely, likely.probability >= Self.correctionConfidence, likely.step != lastStep else {
            disagreement = nil
            return nil
        }
        if let previous = disagreement, (previous.step...(previous.step + 2)).contains(likely.step) {
            disagreement = (likely.step, previous.count + 1)
        } else {
            disagreement = (likely.step, 1)
        }
        guard disagreement!.count >= Self.correctionNotes else { return nil }
        disagreement = nil
        let step = likely.step
        let chord = score.steps[step].noteIndices
        // Notes of that chord you've just played count as played.
        let recent = Set(history.suffix(chord.count))
        let heard = Set(chord.filter { recent.contains(score.notes[$0].midi) })
        moveTo(step, heard: heard)
        guard let match = chord.first(where: { score.notes[$0].midi == pitch }) else { return nil }
        return .relocated(match)
    }

    private mutating func advance() {
        stepIndex += 1
        pending = isAtEnd ? [] : Set(score.steps[stepIndex].noteIndices)
    }

    /// Finds the nearby chord containing `pitch` whose lead-in best matches the notes just played.
    /// Needs at least three of the last four notes to fit, so one slip doesn't send it wandering.
    /// It only looks one or two chords either side of where you are: jumping by bars was too shaky,
    /// because a wrong note often happens to fit a passage further away.
    private func relocate(_ pitch: UInt8, previous: [UInt8]) -> (step: Int, note: Int)? {
        guard previous.count >= 3, !score.steps.isEmpty else { return nil }
        let current = min(stepIndex, score.steps.count - 1)
        let range = max(0, current - Self.maxSkip)...min(score.steps.count - 1, current + Self.maxSkip)
        var best: (step: Int, note: Int, score: Int, distance: Int)?
        for step in range where step != stepIndex {
            guard let note = score.steps[step].noteIndices.first(where: { score.notes[$0].midi == pitch }) else { continue }
            var context = Set<UInt8>()
            for s in max(0, step - 5)...step {
                for i in score.steps[s].noteIndices { context.insert(score.notes[i].midi) }
            }
            let fit = previous.filter { context.contains($0) }.count
            guard fit >= min(3, previous.count) else { continue }
            // Prefer the best fit, then the nearest spot, then forward over backward.
            let distance = abs(step - current) * 2 + (step < current ? 1 : 0)
            if best == nil || fit > best!.score || (fit == best!.score && distance < best!.distance) {
                best = (step, note, fit, distance)
            }
        }
        return best.map { ($0.step, $0.note) }
    }

    /// Chords the follower may skip by itself, forward or back.
    static let maxSkip = 2
}

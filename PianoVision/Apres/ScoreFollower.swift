import Foundation

/// Keeps track of where you are in the score. Normally it waits for every note of the current
/// chord. If you go back and replay a passage, or skip ahead, it notices from the last few notes
/// you played and jumps to that spot.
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

    var isAtEnd: Bool { stepIndex >= score.steps.count }

    init(score: Score) {
        self.score = score
        pending = Set(score.steps.first?.noteIndices ?? [])
    }

    mutating func play(_ pitch: UInt8) -> Result {
        let previous = Array(history.suffix(4))
        history.append(pitch)
        if history.count > 12 { history.removeFirst(history.count - 12) }

        if let match = pending.first(where: { score.notes[$0].midi == pitch }) {
            pending.remove(match)
            if pending.isEmpty { advance() }
            return .matched(match)
        }
        guard let (step, match) = relocate(pitch, previous: previous) else { return .wrong }
        stepIndex = step
        pending = Set(score.steps[step].noteIndices)
        pending.remove(match)
        if pending.isEmpty { advance() }
        return .relocated(match)
    }

    private mutating func advance() {
        stepIndex += 1
        pending = isAtEnd ? [] : Set(score.steps[stepIndex].noteIndices)
    }

    /// Finds the nearby chord containing `pitch` whose lead-in best matches the notes just played.
    /// Needs at least three of the last four notes to fit, so one slip doesn't send it wandering.
    private func relocate(_ pitch: UInt8, previous: [UInt8]) -> (step: Int, note: Int)? {
        guard previous.count >= 3, !score.steps.isEmpty else { return nil }
        let current = min(stepIndex, score.steps.count - 1)
        let range = max(0, current - 120)...min(score.steps.count - 1, current + 24)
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
}

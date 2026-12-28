import Foundation

/// Where you are in a playalong song and which notes you've hit. Song times are in seconds at the
/// file's own tempo; `rate` is how fast you're playing it (0.5 = half speed).
struct PlayalongEngine {
    enum Outcome: Equatable { case pending, hit, missed }

    /// How early or late (in real seconds) a note still counts.
    static let window = 0.3

    let notes: [SongNote]
    let length: Double
    /// Whole bars of count-in before the first beat, at least three seconds at the original tempo.
    let leadIn: Double

    private(set) var outcomes: [Outcome]
    private(set) var playhead: Double
    private(set) var hits = 0
    private(set) var misses = 0
    /// Everything before this has been hit or missed.
    private var firstPending = 0

    init(song: Song) {
        notes = Self.playable(song.notes)
        length = notes.map(\.end).max() ?? 0
        let bar = song.timeSignature.quartersPerBar * 60 / max(song.initialBPM, 1)
        leadIn = bar * max((3 / bar).rounded(.up), 1)
        outcomes = Array(repeating: .pending, count: notes.count)
        playhead = -leadIn
    }

    /// Fits a song to one 88-key piano: drops notes off either end, merges the same key struck by
    /// two hands at once, and ends a note just before its key is needed again.
    static func playable(_ notes: [SongNote]) -> [SongNote] {
        var result: [SongNote] = []
        var latest: [UInt8: Int] = [:]
        for note in notes.sorted(by: { ($0.start, $0.note) < ($1.start, $1.note) })
        where KeyboardGeometry.noteRange.contains(note.note) {
            if let index = latest[note.note] {
                let previous = result[index]
                if note.start - previous.start < 0.03 {
                    result[index] = previous.lasting(max(previous.end, note.end) - previous.start)
                    continue
                }
                if previous.end > note.start - 0.03 {
                    result[index] = previous.lasting(max(note.start - 0.03 - previous.start, 0.02))
                }
            }
            latest[note.note] = result.count
            result.append(note)
        }
        return result
    }

    /// Moves the song on. When waiting for you, it stops at the first note you haven't played.
    mutating func advance(by seconds: Double, rate: Double, waiting: Bool) {
        var next = playhead + seconds * rate
        skipResolved()
        if waiting, firstPending < notes.count { next = min(next, max(playhead, notes[firstPending].start)) }
        playhead = next
        guard !waiting else { return }
        for index in firstPending..<notes.count {
            guard notes[index].start + Self.window * rate < playhead else { break }
            if outcomes[index] == .pending {
                outcomes[index] = .missed
                misses += 1
            }
        }
        skipResolved()
    }

    /// A key you pressed: the note it plays, or nil if it isn't one that's due.
    mutating func play(_ pitch: UInt8, rate: Double, waiting: Bool) -> Int? {
        let window = Self.window * rate
        var best: Int?
        for index in firstPending..<notes.count {
            let start = notes[index].start
            if start > playhead + window { break }
            guard outcomes[index] == .pending, notes[index].note == pitch,
                  waiting || start >= playhead - window else { continue }
            if let current = best, abs(notes[current].start - playhead) <= abs(start - playhead) { continue }
            best = index
            if waiting { break }   // the earliest one is what's holding the song up
        }
        guard let best else { return nil }
        outcomes[best] = .hit
        hits += 1
        skipResolved()
        return best
    }

    private mutating func skipResolved() {
        while firstPending < notes.count, outcomes[firstPending] != .pending { firstPending += 1 }
    }
}

private extension SongNote {
    func lasting(_ duration: Double) -> SongNote {
        SongNote(note: note, velocity: velocity, start: start, duration: duration, track: track)
    }
}

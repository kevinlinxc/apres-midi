import Foundation
import Observation

/// Plays a song as if it were coming from the piano, so the visuals can be tried without
/// a keyboard (including in the Simulator).
@MainActor
@Observable
final class DemoPlayer {
    @ObservationIgnored private var task: Task<Void, Never>?
    private(set) var isPlaying = false

    func play(_ song: Song, send: @escaping @MainActor (MIDIEvent) -> Void) {
        stop()
        var timeline: [(time: Double, event: MIDIEvent)] = []
        for note in song.notes {
            timeline.append((note.start, .noteOn(note: note.note, velocity: max(note.velocity, 1))))
            timeline.append((note.end - 0.01, .noteOff(note: note.note)))
        }
        timeline.sort { $0.time < $1.time }

        isPlaying = true
        task = Task { @MainActor [weak self] in
            let start = Date()
            for item in timeline {
                let wait = item.time - Date().timeIntervalSince(start)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if Task.isCancelled { return }
                send(item.event)
            }
            self?.task = nil
            self?.isPlaying = false
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isPlaying = false
    }
}

import RealityKit
import SwiftUI

/// Learn a song: notes from a MIDI file fall toward the keys. In "Wait for me" mode the song
/// pauses until you play the notes that have arrived.
@MainActor
final class SongMode: VisualMode {
    static let id = "song"
    static let displayName = "Learn a Song"
    static let systemImage = "music.note.list"
    static let summary = "Notes from a MIDI file fall onto the keys. Wait mode pauses until you play them."

    let root = Entity()
    private let context: ModeContext
    private let materials = MaterialCache()
    private let unitBox = MeshResource.generateBox(size: 1)
    let state = PlaybackState()

    @Observable final class PlaybackState {
        var isPlaying = false
        var waitForMe = true
        var speed: Double = 1.0
        var lookahead: Double = 3.0        // seconds of music visible above the keys
        var fallHeight: Float = 0.7        // metres
        var playhead: Double = -2          // seconds; starts with a short lead-in
        var isWaiting = false
        var hits = 0
        var misses = 0
        var loadedSongID: Song.ID?
    }

    private var song: Song?
    private var spawnIndex = 0
    private var falling: [Int: ModelEntity] = [:]       // note index -> entity
    private var resolved = Set<Int>()                   // hit or missed
    private var keyPlates: [UInt8: (entity: ModelEntity, flash: Float, color: UIColor)] = [:]

    init(context: ModeContext) {
        self.context = context
    }

    // MARK: Song control

    func load(_ song: Song?) {
        reset()
        self.song = song
        state.loadedSongID = song?.id
    }

    func restart() {
        let song = self.song
        load(song)
    }

    private func ensureSongLoaded() {
        if state.loadedSongID != context.selectedSong?.id { load(context.selectedSong) }
    }

    // MARK: VisualMode

    func noteOn(_ note: UInt8, velocity: UInt8, at time: TimeInterval) {
        guard let song else { return }
        let tolerance = 0.25
        // Accept the earliest unresolved matching note near the playhead (or overdue, when waiting).
        let window = (state.playhead - tolerance)...(state.playhead + tolerance)
        var matched = false
        for index in max(0, firstUnresolvedIndex() - 4)..<song.notes.count {
            let candidate = song.notes[index]
            if candidate.start > window.upperBound { break }
            guard !resolved.contains(index), candidate.note == note else { continue }
            if window.contains(candidate.start) || (state.waitForMe && candidate.start <= state.playhead) {
                resolved.insert(index)
                state.hits += 1
                falling[index]?.model?.materials = [materials.unlit(.white, opacity: 0.9)]
                matched = true
                break
            }
        }
        flash(note, color: matched ? .systemGreen : UIColor.systemRed.withAlphaComponent(0.6))
    }

    func noteOff(_ note: UInt8, at time: TimeInterval) {}

    func update(deltaTime: Float, time: TimeInterval) {
        ensureSongLoaded()
        guard let song else { return }

        if state.isPlaying {
            var next = state.playhead + Double(deltaTime) * state.speed
            state.isWaiting = false
            if state.waitForMe, let pending = earliestUnresolvedStart(), pending <= next {
                next = max(state.playhead, pending)
                state.isWaiting = true
            }
            state.playhead = next
            if !state.waitForMe { markMissed(before: state.playhead - 0.3) }
            if state.playhead > song.length + 1 { state.isPlaying = false }
        }

        spawnUpcoming(song)
        layoutFalling(song)
        updatePlates(song, deltaTime: deltaTime)
    }

    func reset() {
        falling.values.forEach { $0.removeFromParent() }
        falling.removeAll()
        resolved.removeAll()
        spawnIndex = 0
        state.playhead = -2
        state.isPlaying = false
        state.isWaiting = false
        state.hits = 0
        state.misses = 0
    }

    func makeControls() -> AnyView {
        AnyView(SongControls(mode: self, state: state))
    }

    // MARK: Internals

    private func firstUnresolvedIndex() -> Int {
        guard let song else { return 0 }
        var index = 0
        while index < song.notes.count, resolved.contains(index) { index += 1 }
        return index
    }

    private func earliestUnresolvedStart() -> Double? {
        guard let song else { return nil }
        let index = firstUnresolvedIndex()
        return index < song.notes.count ? song.notes[index].start : nil
    }

    private func markMissed(before time: Double) {
        guard let song else { return }
        for index in firstUnresolvedIndex()..<song.notes.count {
            let note = song.notes[index]
            if note.start >= time { break }
            if resolved.insert(index).inserted {
                state.misses += 1
                falling[index]?.components.set(OpacityComponent(opacity: 0.25))
            }
        }
    }

    private func spawnUpcoming(_ song: Song) {
        while spawnIndex < song.notes.count, song.notes[spawnIndex].start < state.playhead + state.lookahead {
            let note = song.notes[spawnIndex]
            let color = song.trackCount > 1 ? Palette.track(note.track) : Palette.track(note.note < 60 ? 1 : 0)
            let entity = ModelEntity(mesh: unitBox, materials: [materials.unlit(color, opacity: 0.85)])
            root.addChild(entity)
            falling[spawnIndex] = entity
            spawnIndex += 1
        }
    }

    private func layoutFalling(_ song: Song) {
        let geometry = context.geometry
        let metresPerSecond = state.fallHeight / Float(state.lookahead)
        for (index, entity) in falling {
            let note = song.notes[index]
            let bottom = Float(note.start - state.playhead) * metresPerSecond
            let top = Float(note.end - state.playhead) * metresPerSecond
            if top < 0 {
                entity.removeFromParent()
                falling[index] = nil
                continue
            }
            let visibleBottom = max(bottom, 0)
            let height = max(top - visibleBottom, 0.004)
            let width = geometry.keyWidth(note.note) * 0.85
            entity.position = [geometry.x(note.note),
                               geometry.surfaceY(note.note) + 0.01 + visibleBottom + height / 2,
                               -geometry.whiteKeyDepth + 0.02]
            entity.scale = [width, height, width * 0.5]
        }
    }

    private func updatePlates(_ song: Song, deltaTime: Float) {
        // Highlight keys whose notes are due right now.
        var due = Set<UInt8>()
        for (index, _) in falling where !resolved.contains(index) {
            let note = song.notes[index]
            if note.start <= state.playhead + 0.12, note.end >= state.playhead { due.insert(note.note) }
        }
        for note in due { plate(for: note).entity.isEnabled = true }
        for (note, var plate) in keyPlates {
            plate.flash = max(0, plate.flash - deltaTime * 2.5)
            keyPlates[note] = plate
            let isDue = due.contains(note)
            let opacity = isDue ? 0.6 : plate.flash
            plate.entity.isEnabled = opacity > 0.01
            plate.entity.model?.materials = [materials.unlit(isDue && plate.flash < 0.05 ? .white : plate.color)]
            plate.entity.components.set(OpacityComponent(opacity: opacity))
        }
    }

    private func flash(_ note: UInt8, color: UIColor) {
        var entry = plate(for: note)
        entry.flash = 1
        entry.color = color
        keyPlates[note] = entry
    }

    private func plate(for note: UInt8) -> (entity: ModelEntity, flash: Float, color: UIColor) {
        if let existing = keyPlates[note] { return existing }
        let geometry = context.geometry
        let depth = KeyboardGeometry.isBlack(note) ? geometry.blackKeyDepth : geometry.whiteKeyDepth
        let entity = ModelEntity(mesh: .generateBox(width: geometry.keyWidth(note), height: 0.002, depth: depth * 0.9),
                                 materials: [materials.unlit(.white)])
        entity.position = [geometry.x(note), geometry.surfaceY(note) + 0.003, geometry.centerZ(note)]
        entity.isEnabled = false
        root.addChild(entity)
        let entry = (entity: entity, flash: Float(0), color: UIColor.white)
        keyPlates[note] = entry
        return entry
    }
}

private struct SongControls: View {
    let mode: SongMode
    @Bindable var state: SongMode.PlaybackState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(state.isPlaying ? "Pause" : "Play", systemImage: state.isPlaying ? "pause.fill" : "play.fill") {
                    state.isPlaying.toggle()
                }
                Button("Restart", systemImage: "backward.end.fill") { mode.restart() }
                Spacer()
                Text("Hits \(state.hits) · Misses \(state.misses)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if state.isWaiting {
                Label("Waiting for you to play the highlighted keys", systemImage: "hand.point.down.fill")
                    .font(.callout)
                    .foregroundStyle(.yellow)
            }
            Toggle("Wait for me", isOn: $state.waitForMe)
            LabeledContent("Tempo \(Int(state.speed * 100))%") {
                Slider(value: $state.speed, in: 0.25...1.5, step: 0.05)
            }
            LabeledContent("Look-ahead") {
                Slider(value: $state.lookahead, in: 1.5...6)
            }
        }
    }
}

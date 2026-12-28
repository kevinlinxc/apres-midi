import QuartzCore
import RealityKit
import SwiftUI

/// Playalong mode: a MIDI file's notes stream down onto the piano's keys, the keys to play light up,
/// and what you play is recorded.
@MainActor
@Observable
final class PlayalongStage {
    /// `ready` is at the top of the song, waiting for the pill's play button.
    enum Phase: Equatable { case idle, ready, playing, paused, finished }

    static let bpmRange = 20...300

    // MARK: State for the UI

    private(set) var phase: Phase = .idle
    private(set) var song: Song?
    /// Shown and changed on the pill. Songs whose tempo moves keep their shape, scaled by this.
    var bpm = 120 {
        didSet {
            let clamped = min(max(bpm, Self.bpmRange.lowerBound), Self.bpmRange.upperBound)
            if clamped != bpm { bpm = clamped }
        }
    }
    /// Hold the song at each note until you play it.
    var waitForMe = UserDefaults.standard.bool(forKey: "Playalong.waitForMe") {
        didSet { UserDefaults.standard.set(waitForMe, forKey: "Playalong.waitForMe") }
    }
    private(set) var hits = 0
    private(set) var noteTotal = 0

    var isActive: Bool { phase != .idle }
    var originalBPM: Int { Self.originalBPM(of: song) }
    private var rate: Double { Double(bpm) / Double(originalBPM) }

    private static func originalBPM(of song: Song?) -> Int {
        let main = Int((song?.mainBPM ?? 120).rounded())
        return min(max(main, bpmRange.lowerBound), bpmRange.upperBound)
    }

    // MARK: Wiring

    /// Lives in keyboard space.
    @ObservationIgnored let root = Entity()
    @ObservationIgnored var geometry = KeyboardGeometry() { didSet { if geometry != oldValue { buildKeys() } } }
    @ObservationIgnored let store: SongStore

    @ObservationIgnored private var engine: PlayalongEngine?
    @ObservationIgnored private var recorder = TakeRecorder()
    /// Real seconds the song has been running, pauses left out: the recording's clock.
    @ObservationIgnored private var clock = 0.0
    @ObservationIgnored private var lastFrame: TimeInterval?
    /// The tempo the take is written at, so its bar lines match the song's.
    @ObservationIgnored private var takeBPM = 120.0

    // MARK: Scene

    /// Seconds of song visible above the keys, and how long a stretch of lane that takes up.
    private static let lookahead = 3.0
    private static let laneLength: Float = 0.65
    /// The lane leans away from you, so you look at it squarely from the bench.
    private static let laneTilt = simd_quatf(angle: -.pi / 6, axis: [1, 0, 0])

    @ObservationIgnored private let lane = Entity()
    @ObservationIgnored private let laneLines = Entity()
    @ObservationIgnored private let keys = Entity()
    @ObservationIgnored private let unitBox = MeshResource.generateBox(size: 1)
    @ObservationIgnored private let materials = MaterialCache()
    @ObservationIgnored private var bars: [Int: Bar] = [:]
    @ObservationIgnored private var spareBars: [ModelEntity] = []
    /// Notes before this have streamed all the way into their keys.
    @ObservationIgnored private var firstVisible = 0
    @ObservationIgnored private var keyLights: [UInt8: KeyLight] = [:]
    @ObservationIgnored private var wrongKeys: [UInt8: Double] = [:]   // key -> seconds of red left

    private struct Bar {
        let entity: ModelEntity
        var outcome: PlayalongEngine.Outcome
    }

    private struct KeyLight {
        let entity: ModelEntity
        var colour: UIColor?
        var opacity: Float = 0
    }

    init(store: SongStore) {
        self.store = store
        root.addChild(lane)
        root.addChild(keys)
        lane.addChild(laneLines)
        root.isEnabled = false
        buildKeys()
    }

    // MARK: Transport

    func open(_ song: Song) {
        close()
        self.song = song
        bpm = Self.originalBPM(of: song)
        rewind()
        phase = .ready
        root.isEnabled = true
    }

    func togglePlaying() {
        switch phase {
        case .ready, .paused: play()
        case .playing: pause()
        case .finished: restart()
        case .idle: break
        }
    }

    private func play() {
        if phase == .ready { takeBPM = (song?.initialBPM ?? 120) * rate }
        lastFrame = nil
        phase = .playing
        recorder.resume(at: clock)
    }

    func pause() {
        guard phase == .playing else { return }
        recorder.pause(at: clock)
        phase = .paused
    }

    /// Back to the count-in and straight off again. What you'd played so far is kept.
    func restart() {
        guard isActive else { return }
        saveTake()
        rewind()
        phase = .ready
        play()
    }

    func close() {
        guard isActive else { return }
        saveTake()
        phase = .idle
        root.isEnabled = false
        clearBars()
        engine = nil
    }

    private func rewind() {
        guard let song else { return }
        clearBars()
        let engine = PlayalongEngine(song: song)
        self.engine = engine
        noteTotal = engine.notes.count
        hits = 0
        clock = 0
        recorder.clear()
    }

    private func finish() {
        saveTake()
        phase = .finished
    }

    private func saveTake() {
        recorder.pause(at: clock)
        defer { recorder.clear() }
        guard let song, recorder.noteCount > 0 else { return }
        let data = MIDIFileWriter.data(recorder.entries, title: song.title, bpm: takeBPM, timeSignature: song.timeSignature)
        store.saveTake(data, title: song.title)
    }

    // MARK: MIDI

    /// The recording's clock right now, between frames.
    private var eventTime: Double {
        guard phase == .playing, let lastFrame else { return clock }
        return clock + min(max(CACurrentMediaTime() - lastFrame, 0), Self.longestFrame)
    }
    private static let longestFrame = 0.25

    /// Keep the pedals up to date even outside a song, so a take can start with one held.
    func pedal(_ controller: UInt8, value: UInt8) {
        recorder.record(.controlChange(controller: controller, value: value), at: eventTime)
    }

    func noteOn(_ note: UInt8, velocity: UInt8) {
        recorder.record(.noteOn(note: note, velocity: velocity), at: eventTime)
        guard phase == .playing, engine != nil else { return }
        if engine?.play(note, rate: rate, waiting: waitForMe) != nil {
            hits = engine?.hits ?? hits
            wrongKeys[note] = nil
        } else if (engine?.playhead ?? 0) > -PlayalongEngine.window * rate {
            wrongKeys[note] = 0.45   // but not for warming up during the count-in
        }
    }

    func noteOff(_ note: UInt8) {
        recorder.record(.noteOff(note: note), at: eventTime)
    }

    // MARK: Per frame

    func update(time: TimeInterval) {
        guard isActive else { return }
        let elapsed = min(max(time - (lastFrame ?? time), 0), Self.longestFrame)
        lastFrame = time
        if phase == .playing {
            clock += elapsed
            engine?.advance(by: elapsed, rate: rate, waiting: waitForMe)
        }
        for (note, left) in wrongKeys { wrongKeys[note] = left > elapsed ? left - elapsed : nil }
        layoutBars()
        lightKeys()
        // A moment past the last note, so its release is recorded too.
        if phase == .playing, let engine, engine.playhead > engine.length + 1.5 * rate { finish() }
    }

    private func layoutBars() {
        guard let engine else { return }
        let metresPerSecond = Self.laneLength / Float(Self.lookahead)
        let notes = engine.notes
        while firstVisible < notes.count, notes[firstVisible].end <= engine.playhead,
              engine.outcomes[firstVisible] != .pending {
            removeBar(firstVisible)
            firstVisible += 1
        }
        for index in firstVisible..<notes.count {
            let note = notes[index]
            if note.start >= engine.playhead + Self.lookahead { break }
            let bottom = max(Float(note.start - engine.playhead) * metresPerSecond, 0)
            // Stop just short of the end, so repeated notes read as separate.
            let top = min(Float(note.end - engine.playhead) * metresPerSecond - 0.003, Self.laneLength)
            guard top > bottom || note.start >= engine.playhead else { removeBar(index); continue }
            let height = max(top - bottom, 0.004)
            let outcome = engine.outcomes[index]
            let entity: ModelEntity
            if let bar = bars[index] {
                entity = bar.entity
                if bar.outcome != outcome {
                    entity.model?.materials = [material(for: note, outcome: outcome)]
                    bars[index]?.outcome = outcome
                }
            } else {
                entity = spareBars.popLast() ?? ModelEntity(mesh: unitBox)
                entity.model?.materials = [material(for: note, outcome: outcome)]
                entity.isEnabled = true
                if entity.parent == nil { lane.addChild(entity) }
                bars[index] = Bar(entity: entity, outcome: outcome)
            }
            let width = geometry.keyWidth(note.note) * 0.85
            entity.position = [geometry.x(note.note), bottom + height / 2, 0]
            entity.scale = [width, height, 0.005]
        }
    }

    private func removeBar(_ index: Int) {
        guard let bar = bars.removeValue(forKey: index) else { return }
        bar.entity.isEnabled = false
        spareBars.append(bar.entity)
    }

    private func clearBars() {
        for index in Array(bars.keys) { removeBar(index) }
        firstVisible = 0
        wrongKeys = [:]
        for note in KeyboardGeometry.noteRange { light(note, colour: nil, opacity: 0) }
    }

    /// Keys glow faintly as their note comes in, fully when it's time to play, and brighter still
    /// for as long as a note you hit should be held. Wrong keys flash red.
    private func lightKeys() {
        guard let engine else { return }
        var wanted: [UInt8: (colour: UIColor, opacity: Float)] = [:]
        for index in firstVisible..<engine.notes.count {
            let note = engine.notes[index]
            let wait = (note.start - engine.playhead) / rate
            if wait > 0.7 { break }
            let opacity: Float
            var colour = Self.colour(for: note, tracks: song?.trackCount ?? 1)
            switch engine.outcomes[index] {
            case .pending: opacity = wait <= 0 ? 0.9 : 0.5 * Float(1 - wait / 0.7) + 0.05
            case .hit where note.end > engine.playhead:
                opacity = 0.95
                colour = Effects.bright(colour, 0.6)
            default: continue
            }
            if opacity > wanted[note.note]?.opacity ?? 0 { wanted[note.note] = (colour, opacity) }
        }
        for (note, left) in wrongKeys where wanted[note] == nil {
            wanted[note] = (.systemRed, Float(min(left / 0.3, 1)) * 0.8)
        }
        for note in KeyboardGeometry.noteRange { light(note, colour: wanted[note]?.colour, opacity: wanted[note]?.opacity ?? 0) }
    }

    private func light(_ note: UInt8, colour: UIColor?, opacity: Float) {
        guard var key = keyLights[note], key.opacity != opacity || (colour != nil && key.colour != colour) else { return }
        if let colour, key.colour != colour {
            key.entity.model?.materials = [materials.unlit(colour)]
            key.colour = colour
        }
        key.opacity = opacity
        key.entity.isEnabled = opacity > 0
        key.entity.components.set(OpacityComponent(opacity: opacity))
        keyLights[note] = key
    }

    // MARK: Look

    /// One colour per hand: by track, or either side of middle C when there's only one.
    private static func colour(for note: SongNote, tracks: Int) -> UIColor {
        Palette.track(tracks > 1 ? note.track : (note.note < 60 ? 1 : 0))
    }

    private func material(for note: SongNote, outcome: PlayalongEngine.Outcome) -> UnlitMaterial {
        let colour = Self.colour(for: note, tracks: song?.trackCount ?? 1)
        switch outcome {
        case .hit: return materials.unlit(Effects.bright(colour, 0.6))
        case .missed: return materials.unlit(UIColor(white: 0.45, alpha: 1), opacity: 0.5)
        case .pending:
            // Black keys' notes are a shade deeper, to tell them from their neighbours.
            guard KeyboardGeometry.isBlack(note.note) else { return materials.unlit(colour) }
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            colour.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            return materials.unlit(UIColor(hue: h, saturation: s, brightness: b * 0.62, alpha: 1))
        }
    }

    /// Everything that depends on where the keys are: the lights on them, and the lane they stand under.
    private func buildKeys() {
        keys.children.removeAll()
        keyLights = [:]
        for note in KeyboardGeometry.noteRange {
            let depth = KeyboardGeometry.isBlack(note) ? geometry.blackKeyDepth : geometry.whiteKeyDepth
            let entity = ModelEntity(mesh: .generateBox(width: geometry.keyWidth(note), height: 0.001, depth: depth * 0.95),
                                     materials: [materials.unlit(.white)])
            entity.position = geometry.keyTop(note) + [0, 0.003, 0]
            entity.isEnabled = false
            keys.addChild(entity)
            keyLights[note] = KeyLight(entity: entity)
        }

        lane.position = [0, geometry.blackKeyHeight + 0.006, -geometry.whiteKeyDepth]
        lane.orientation = Self.laneTilt
        laneLines.children.removeAll()
        // The line notes land on, and a faint one up from the left of every C to find your place by.
        let landing = ModelEntity(mesh: .generateBox(width: geometry.length, height: 0.002, depth: 0.002),
                                  materials: [materials.unlit(.white, opacity: 0.7)])
        landing.position = [geometry.centerX, 0, 0]
        laneLines.addChild(landing)
        for note in KeyboardGeometry.noteRange where note % 12 == 0 {
            let line = ModelEntity(mesh: .generateBox(width: 0.001, height: Self.laneLength, depth: 0.001),
                                   materials: [materials.unlit(.white, opacity: 0.18)])
            line.position = [geometry.x(note) - geometry.whiteKeyWidth / 2, Self.laneLength / 2, -0.004]
            laneLines.addChild(line)
        }
    }
}

import Foundation

/// Records what you play, with your own timing, dynamics and pedalling. The clock is real time that
/// only runs while the song does, so pausing leaves no gap in the recording.
struct TakeRecorder {
    struct Entry: Equatable {
        let time: Double
        let event: MIDIEvent
    }

    /// Sustain, sostenuto and soft pedals.
    static let pedals: Set<UInt8> = [64, 66, 67]

    private(set) var entries: [Entry] = []
    private(set) var isRunning = false
    private var held: Set<UInt8> = []
    /// Where the pedals are right now, followed even while paused.
    private var pedalPositions: [UInt8: UInt8] = [:]

    var noteCount: Int { entries.count { if case .noteOn = $0.event { true } else { false } } }

    mutating func resume(at time: Double) {
        guard !isRunning else { return }
        isRunning = true
        for (pedal, value) in pedalPositions.sorted(by: { $0.key < $1.key }) where value > 0 {
            entries.append(Entry(time: time, event: .controlChange(controller: pedal, value: value)))
        }
    }

    /// Lifts everything still down, so nothing hangs across a pause or past the end.
    mutating func pause(at time: Double) {
        guard isRunning else { return }
        for note in held.sorted() { entries.append(Entry(time: time, event: .noteOff(note: note))) }
        held = []
        for (pedal, value) in pedalPositions.sorted(by: { $0.key < $1.key }) where value > 0 {
            entries.append(Entry(time: time, event: .controlChange(controller: pedal, value: 0)))
        }
        isRunning = false
    }

    mutating func record(_ event: MIDIEvent, at time: Double) {
        switch event {
        case let .noteOn(note, _):
            guard isRunning else { return }
            held.insert(note)
        case let .noteOff(note):
            guard isRunning, held.remove(note) != nil else { return }
        case let .controlChange(controller, value):
            // The same pedal can report through two connections; keep only real changes.
            guard Self.pedals.contains(controller), pedalPositions[controller] != value else { return }
            pedalPositions[controller] = value
            guard isRunning else { return }
        }
        entries.append(Entry(time: time, event: event))
    }

    /// Starts a new take, remembering which pedals are down.
    mutating func clear() {
        entries = []
        held = []
        isRunning = false
    }
}

/// Writes a Standard MIDI File (format 0) with a steady tempo.
enum MIDIFileWriter {
    static let ticksPerQuarter = 480

    static func data(_ entries: [TakeRecorder.Entry], title: String, bpm: Double,
                     timeSignature: TimeSignature = TimeSignature()) -> Data {
        var track: [UInt8] = []
        func meta(_ type: UInt8, _ payload: [UInt8]) {
            track += [0x00, 0xFF, type] + variableLength(payload.count) + payload
        }
        meta(0x03, Array(title.utf8))
        let micros = min(max(Int((60_000_000 / bpm).rounded()), 1), 0xFF_FFFF)
        meta(0x51, [UInt8(micros >> 16 & 0xFF), UInt8(micros >> 8 & 0xFF), UInt8(micros & 0xFF)])
        meta(0x58, [UInt8(clamping: timeSignature.numerator), UInt8(clamping: timeSignature.denominatorPower), 24, 8])

        var lastTick = 0
        for entry in entries {
            // From the absolute time, so rounding never adds up.
            let tick = max(Int((entry.time * 1_000_000 / Double(micros) * Double(ticksPerQuarter)).rounded()), lastTick)
            track += variableLength(tick - lastTick)
            lastTick = tick
            switch entry.event {
            case let .noteOn(note, velocity): track += [0x90, note, max(velocity, 1)]
            case let .noteOff(note): track += [0x80, note, 64]
            case let .controlChange(controller, value): track += [0xB0, controller, value]
            }
        }
        track += [0x00, 0xFF, 0x2F, 0x00]

        var file = Array("MThd".utf8) + [0, 0, 0, 6, 0, 0, 0, 1]
        file += [UInt8(ticksPerQuarter >> 8), UInt8(ticksPerQuarter & 0xFF)]
        file += Array("MTrk".utf8)
        file += (0..<4).map { UInt8(track.count >> (24 - 8 * $0) & 0xFF) }
        return Data(file + track)
    }

    private static func variableLength(_ value: Int) -> [UInt8] {
        var bytes = [UInt8(value & 0x7F)]
        var rest = value >> 7
        while rest > 0 {
            bytes.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
            rest >>= 7
        }
        return bytes
    }
}

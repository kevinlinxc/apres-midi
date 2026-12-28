import Foundation

/// A note in a song, with times in seconds.
struct SongNote: Hashable, Sendable {
    let note: UInt8
    let velocity: UInt8
    let start: Double
    let duration: Double
    let track: Int
    var end: Double { start + duration }
}

struct TimeSignature: Hashable, Sendable {
    var numerator = 4
    /// 2 = quarter notes, 3 = eighths, as MIDI files store it.
    var denominatorPower = 2
    var quartersPerBar: Double { Double(numerator) * 4 / pow(2, Double(denominatorPower)) }
}

struct Song: Identifiable, Hashable, Sendable {
    let id = UUID()
    let title: String
    let notes: [SongNote]           // sorted by start
    let trackCount: Int
    /// The tempo that covers most of the song: what "original tempo" means when it changes along the way.
    var mainBPM: Double = 120
    /// The tempo at the very start.
    var initialBPM: Double = 120
    var timeSignature = TimeSignature()
    /// Set for songs you imported (they live in the app's Documents folder).
    var importedURL: URL?
    var length: Double { notes.map(\.end).max() ?? 0 }
}

enum MIDIFileError: Error, LocalizedError {
    case notAMIDIFile, truncated, unsupportedTiming

    var errorDescription: String? {
        switch self {
        case .notAMIDIFile: return "That file isn't a Standard MIDI File."
        case .truncated: return "The MIDI file is truncated."
        case .unsupportedTiming: return "SMPTE-timed MIDI files aren't supported."
        }
    }
}

/// Minimal Standard MIDI File (format 0/1) reader: notes plus the tempo map. Drums are left out.
enum MIDIFileParser {
    static func load(url: URL) throws -> Song {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        return try parse(data, title: url.deletingPathExtension().lastPathComponent)
    }

    static func parse(_ data: Data, title: String) throws -> Song {
        var reader = ByteReader(bytes: [UInt8](data))
        guard try reader.string(4) == "MThd" else { throw MIDIFileError.notAMIDIFile }
        let headerLength = Int(try reader.uint32())
        _ = try reader.uint16()                          // format
        let trackCount = Int(try reader.uint16())
        let division = try reader.uint16()
        guard division & 0x8000 == 0 else { throw MIDIFileError.unsupportedTiming }
        let ticksPerQuarter = Double(division)
        try reader.skip(headerLength - 6)

        struct RawNote { let note: UInt8; let velocity: UInt8; let startTick: Int; let endTick: Int; let track: Int }
        var tempoChanges: [(tick: Int, microsPerQuarter: Double)] = [(0, 500_000)]
        var timeSignature: TimeSignature?
        var rawNotes: [RawNote] = []
        var tracksWithNotes = Set<Int>()

        for trackIndex in 0..<trackCount {
            guard reader.remaining >= 8 else { break }
            let chunkID = try reader.string(4)
            let length = Int(try reader.uint32())
            guard chunkID == "MTrk" else { try reader.skip(length); continue }
            var track = ByteReader(bytes: try reader.take(length))
            var tick = 0
            var runningStatus: UInt8 = 0
            var open: [UInt16: [(tick: Int, velocity: UInt8)]] = [:]   // key = channel<<8 | note

            while track.remaining > 0 {
                tick += try track.variableLength()
                var status = try track.peek()
                if status & 0x80 != 0 { _ = try track.byte() } else { status = runningStatus }

                switch status {
                case 0xFF:
                    let type = try track.byte()
                    let length = try track.variableLength()
                    let payload = try track.take(length)
                    if type == 0x51, payload.count == 3 {
                        let micros = Double(Int(payload[0]) << 16 | Int(payload[1]) << 8 | Int(payload[2]))
                        if micros > 0 { tempoChanges.append((tick, micros)) }
                    }
                    if type == 0x58, payload.count >= 2, payload[0] > 0, payload[1] <= 6, timeSignature == nil {
                        timeSignature = TimeSignature(numerator: Int(payload[0]), denominatorPower: Int(payload[1]))
                    }
                    if type == 0x2F { track = ByteReader(bytes: []) }
                case 0xF0, 0xF7:
                    try track.skip(try track.variableLength())
                default:
                    guard status & 0x80 != 0 else { throw MIDIFileError.truncated }
                    runningStatus = status
                    let d1 = try track.byte()
                    var d2: UInt8 = 0
                    if MIDIEvent.dataLength(for: status) > 1 { d2 = try track.byte() }
                    guard status & 0x0F != 9 else { continue }   // channel 10 is drums, not keys
                    let key = UInt16(status & 0x0F) << 8 | UInt16(d1)
                    switch MIDIEvent.decode(status: status, data1: d1, data2: d2) {
                    case let .noteOn(note, velocity):
                        open[key, default: []].append((tick, velocity))
                        _ = note
                    case let .noteOff(note):
                        if var stack = open[key], !stack.isEmpty {
                            let started = stack.removeFirst()
                            open[key] = stack
                            rawNotes.append(RawNote(note: note, velocity: started.velocity,
                                                    startTick: started.tick, endTick: max(tick, started.tick + 1),
                                                    track: trackIndex))
                            tracksWithNotes.insert(trackIndex)
                        }
                    default:
                        break
                    }
                }
            }
        }

        // Build a tick -> seconds converter from the tempo map.
        // (A stable sort: when several land on the same tick, the last one in the file wins.)
        let tempo = tempoChanges.enumerated()
            .sorted { ($0.element.tick, $0.offset) < ($1.element.tick, $1.offset) }.map(\.element)
        func seconds(_ tick: Int) -> Double {
            var time = 0.0
            var lastTick = 0
            var micros = 500_000.0
            for change in tempo where change.tick <= tick {
                time += Double(change.tick - lastTick) / ticksPerQuarter * micros / 1_000_000
                lastTick = change.tick
                micros = change.microsPerQuarter
            }
            return time + Double(tick - lastTick) / ticksPerQuarter * micros / 1_000_000
        }

        let orderedTracks = tracksWithNotes.sorted()
        let notes = rawNotes.map { raw -> SongNote in
            let start = seconds(raw.startTick)
            return SongNote(note: raw.note, velocity: raw.velocity, start: start,
                            duration: seconds(raw.endTick) - start,
                            track: orderedTracks.firstIndex(of: raw.track) ?? 0)
        }
        .sorted { ($0.start, $0.note) < ($1.start, $1.note) }

        // Seconds spent at each tempo (to the nearest BPM), up to the last note.
        let lastTick = rawNotes.map(\.endTick).max() ?? 0
        var secondsAtTempo: [Double: Double] = [:]
        for (index, change) in tempo.enumerated() where change.tick < lastTick {
            let end = index + 1 < tempo.count ? min(tempo[index + 1].tick, lastTick) : lastTick
            secondsAtTempo[(60_000_000 / change.microsPerQuarter).rounded(), default: 0] += seconds(end) - seconds(change.tick)
        }
        let initial = 60_000_000 / (tempo.last { $0.tick == 0 }?.microsPerQuarter ?? 500_000)
        let main = secondsAtTempo.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? initial

        return Song(title: title, notes: notes, trackCount: max(orderedTracks.count, 1),
                    mainBPM: main, initialBPM: initial, timeSignature: timeSignature ?? TimeSignature())
    }
}

private struct ByteReader {
    let bytes: [UInt8]
    var offset = 0
    var remaining: Int { bytes.count - offset }

    init(bytes: [UInt8]) { self.bytes = bytes }

    func peek() throws -> UInt8 {
        guard offset < bytes.count else { throw MIDIFileError.truncated }
        return bytes[offset]
    }
    mutating func byte() throws -> UInt8 {
        let value = try peek()
        offset += 1
        return value
    }
    mutating func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, offset + count <= bytes.count else { throw MIDIFileError.truncated }
        defer { offset += count }
        return Array(bytes[offset..<offset + count])
    }
    mutating func skip(_ count: Int) throws { _ = try take(count) }
    mutating func uint16() throws -> UInt16 {
        let b = try take(2)
        return UInt16(b[0]) << 8 | UInt16(b[1])
    }
    mutating func uint32() throws -> UInt32 {
        let b = try take(4)
        return b.reduce(0) { $0 << 8 | UInt32($1) }
    }
    mutating func string(_ count: Int) throws -> String {
        String(decoding: try take(count), as: UTF8.self)
    }
    mutating func variableLength() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let b = try byte()
            value = value << 7 | Int(b & 0x7F)
            if b & 0x80 == 0 { return value }
        }
        return value
    }
}

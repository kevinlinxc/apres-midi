import Foundation

/// A decoded MIDI 1.0 channel message we care about.
enum MIDIEvent: Equatable, Sendable {
    case noteOn(note: UInt8, velocity: UInt8)
    case noteOff(note: UInt8)
    case controlChange(controller: UInt8, value: UInt8)

    /// Sustain pedal (damper) controller number.
    static let sustainController: UInt8 = 64

    /// Decodes a channel voice message. Returns nil for messages we ignore.
    static func decode(status: UInt8, data1: UInt8, data2: UInt8) -> MIDIEvent? {
        switch status & 0xF0 {
        case 0x90:
            return data2 == 0 ? .noteOff(note: data1) : .noteOn(note: data1, velocity: data2)
        case 0x80:
            return .noteOff(note: data1)
        case 0xB0:
            return .controlChange(controller: data1, value: data2)
        default:
            return nil
        }
    }

    /// Number of data bytes that follow a status byte.
    static func dataLength(for status: UInt8) -> Int {
        switch status & 0xF0 {
        case 0xC0, 0xD0: return 1
        case 0x80, 0x90, 0xA0, 0xB0, 0xE0: return 2
        default:
            switch status {
            case 0xF1, 0xF3: return 1
            case 0xF2: return 2
            default: return 0
            }
        }
    }

    var description: String {
        switch self {
        case let .noteOn(n, v): return "Note on \(NoteName.name(n)) vel \(v)"
        case let .noteOff(n): return "Note off \(NoteName.name(n))"
        case let .controlChange(c, v):
            return c == Self.sustainController ? "Sustain \(v >= 64 ? "down" : "up")" : "CC\(c) = \(v)"
        }
    }
}

enum NoteName {
    private static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    static func name(_ note: UInt8) -> String {
        "\(names[Int(note) % 12])\(Int(note) / 12 - 1)"
    }
}

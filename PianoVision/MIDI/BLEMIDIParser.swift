import Foundation

/// Parses Bluetooth LE MIDI packets (MIDI over Bluetooth Low Energy spec, Apple/MMA).
///
/// Packet layout: `[header][timestamp][status][data...][timestamp][status][data...]...`
/// - header: bit7 = 1, bits 5..0 = timestamp high bits
/// - timestamp: bit7 = 1, low 7 bits of a 13-bit ms timestamp
/// - running status is allowed, both with and without a preceding timestamp byte.
struct BLEMIDIParser {
    private var runningStatus: UInt8 = 0
    private var inSysEx = false

    mutating func parse(_ data: Data) -> [MIDIEvent] {
        let bytes = [UInt8](data)
        guard bytes.count > 1, bytes[0] & 0x80 != 0 else { return [] }
        var events: [MIDIEvent] = []
        var i = 1
        let n = bytes.count

        while i < n {
            let byte = bytes[i]

            if inSysEx {
                // SysEx continues until a timestamp + 0xF7. We don't use SysEx; just skip it.
                if byte == 0xF7 { inSysEx = false }
                i += 1
                continue
            }

            if byte & 0x80 != 0 {
                // Timestamp low byte. We use the arrival time instead of the device clock.
                i += 1
                guard i < n else { break }
                let next = bytes[i]
                if next & 0x80 != 0 {
                    i += 1
                    if next == 0xF0 { inSysEx = true; continue }
                    if next >= 0xF8 { continue }                   // realtime, no data, keeps running status
                    if next >= 0xF0 {                              // system common
                        runningStatus = 0
                        i += MIDIEvent.dataLength(for: next)
                        continue
                    }
                    runningStatus = next
                }
            }

            guard runningStatus != 0 else { i += 1; continue }
            let length = MIDIEvent.dataLength(for: runningStatus)
            guard i + length <= n else { break }
            let d1 = length > 0 ? bytes[i] : 0
            let d2 = length > 1 ? bytes[i + 1] : 0
            guard d1 & 0x80 == 0, d2 & 0x80 == 0 else { i += 1; continue }
            if let event = MIDIEvent.decode(status: runningStatus, data1: d1, data2: d2) {
                events.append(event)
            }
            i += length
        }
        return events
    }
}

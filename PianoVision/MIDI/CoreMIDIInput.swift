import CoreMIDI
import Foundation
import Observation

/// Listens to CoreMIDI sources (anything the system already exposes: USB, network sessions,
/// or Bluetooth MIDI devices the OS has connected). Bluetooth LE pianos that the system has
/// not connected are handled directly by `BLEMIDIManager`.
@MainActor
@Observable
final class CoreMIDIInput {
    struct Source: Identifiable, Hashable {
        let id: MIDIUniqueID
        let name: String
        let endpoint: MIDIEndpointRef
    }

    /// nil means "listen to every source".
    var selectedSourceID: MIDIUniqueID? {
        didSet { reconnect() }
    }
    private(set) var sources: [Source] = []
    private(set) var status = "Not started"

    @ObservationIgnored var onEvent: (@MainActor (MIDIEvent) -> Void)?
    @ObservationIgnored private var client = MIDIClientRef()
    @ObservationIgnored private var port = MIDIPortRef()
    @ObservationIgnored private var connected: Set<MIDIEndpointRef> = []

    func start() {
        guard client == 0 else { return }
        var status = MIDIClientCreateWithBlock("PianoVision" as CFString, &client) { [weak self] notification in
            guard notification.pointee.messageID == .msgSetupChanged else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.refreshSources() }
            }
        }
        guard status == noErr else { self.status = "MIDI client error \(status)"; return }

        status = MIDIInputPortCreateWithProtocol(client, "PianoVision Input" as CFString, ._1_0, &port) { [weak self] listPointer, _ in
            let events = CoreMIDIInput.decode(listPointer)
            guard !events.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    events.forEach { self.onEvent?($0) }
                }
            }
        }
        guard status == noErr else { self.status = "MIDI port error \(status)"; return }
        refreshSources()
    }

    func refreshSources() {
        var found: [Source] = []
        for index in 0..<MIDIGetNumberOfSources() {
            let endpoint = MIDIGetSource(index)
            var uniqueID: MIDIUniqueID = 0
            MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID)
            found.append(Source(id: uniqueID, name: Self.displayName(endpoint), endpoint: endpoint))
        }
        sources = found
        reconnect()
    }

    private func reconnect() {
        guard port != 0 else { return }
        for endpoint in connected { MIDIPortDisconnectSource(port, endpoint) }
        connected.removeAll()
        let targets = sources.filter { selectedSourceID == nil || $0.id == selectedSourceID }
        for source in targets where MIDIPortConnectSource(port, source.endpoint, nil) == noErr {
            connected.insert(source.endpoint)
        }
        status = sources.isEmpty ? "No CoreMIDI sources" : "Listening to \(connected.count) of \(sources.count) source(s)"
    }

    private static func displayName(_ object: MIDIObjectRef) -> String {
        var name: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(object, kMIDIPropertyDisplayName, &name) == noErr,
              let value = name?.takeRetainedValue() else { return "Unknown source" }
        return value as String
    }

    /// Decodes MIDI 1.0 channel voice messages from a Universal MIDI Packet event list.
    nonisolated private static func decode(_ list: UnsafePointer<MIDIEventList>) -> [MIDIEvent] {
        var events: [MIDIEvent] = []
        for packetPointer in list.unsafeSequence() {
            let packet = packetPointer.pointee
            let count = min(Int(packet.wordCount), 64)
            withUnsafeBytes(of: packet.words) { raw in
                let words = raw.bindMemory(to: UInt32.self)
                var index = 0
                while index < count {
                    let word = words[index]
                    let type = word >> 28
                    if type == 0x2 {   // MIDI 1.0 channel voice message (32-bit)
                        let status = UInt8((word >> 16) & 0xFF)
                        let d1 = UInt8((word >> 8) & 0x7F)
                        let d2 = UInt8(word & 0x7F)
                        if let event = MIDIEvent.decode(status: status, data1: d1, data2: d2) {
                            events.append(event)
                        }
                    }
                    // UMP sizes in 32-bit words by message type.
                    switch type {
                    case 0x0, 0x1, 0x2, 0x6, 0x7: index += 1
                    case 0x3, 0x4, 0x8, 0x9, 0xA: index += 2
                    case 0xB, 0xC: index += 3
                    default: index += 4
                    }
                }
            }
        }
        return events
    }
}

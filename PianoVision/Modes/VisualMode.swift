import RealityKit
import SwiftUI

/// Shared state that modes can read: key geometry and the song library.
@MainActor
@Observable
final class ModeContext {
    var geometry = KeyboardGeometry()
    var songs: [Song] = []
    var selectedSongID: Song.ID?
    var selectedSong: Song? { songs.first { $0.id == selectedSongID } ?? songs.first }
}

/// A visualisation that lives in keyboard space (see `KeyboardGeometry`).
///
/// To add a mode: make a class conforming to this protocol and append it to `VisualModes.all`.
/// The app parents `root` under the calibrated keyboard, forwards MIDI, and calls `update`
/// once per rendered frame.
@MainActor
protocol VisualMode: AnyObject {
    static var id: String { get }
    static var displayName: String { get }
    static var systemImage: String { get }
    static var summary: String { get }

    init(context: ModeContext)

    var root: Entity { get }

    func noteOn(_ note: UInt8, velocity: UInt8, at time: TimeInterval)
    func noteOff(_ note: UInt8, at time: TimeInterval)
    func sustainChanged(isDown: Bool, at time: TimeInterval)
    func update(deltaTime: Float, time: TimeInterval)
    /// Clear everything currently drawn.
    func reset()
    /// Optional extra controls shown in the main window while the mode is active.
    func makeControls() -> AnyView
}

extension VisualMode {
    func sustainChanged(isDown: Bool, at time: TimeInterval) {}
    func makeControls() -> AnyView { AnyView(EmptyView()) }
}

@MainActor
enum VisualModes {
    static let all: [any VisualMode.Type] = [
        WaterfallMode.self,
        SongMode.self,
        TrailsMode.self,
        PaintedSceneMode.self,
    ]

    static func type(for id: String) -> (any VisualMode.Type)? {
        all.first { $0.id == id }
    }
}

/// Tracks which notes are still sounding once the sustain pedal is taken into account.
struct SustainTracker {
    private(set) var isDown = false
    private var held: Set<UInt8> = []
    private var sustained: Set<UInt8> = []

    mutating func noteOn(_ note: UInt8) {
        held.insert(note)
        sustained.remove(note)
    }

    /// Returns true if the note should stop sounding now (pedal up).
    mutating func noteOff(_ note: UInt8) -> Bool {
        held.remove(note)
        if isDown { sustained.insert(note); return false }
        return true
    }

    /// Returns the notes released by lifting the pedal.
    mutating func setPedal(_ down: Bool) -> Set<UInt8> {
        isDown = down
        guard !down else { return [] }
        defer { sustained.removeAll() }
        return sustained
    }
}

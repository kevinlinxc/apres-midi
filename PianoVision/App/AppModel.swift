import QuartzCore
import RealityKit
import SwiftUI

@MainActor
@Observable
final class AppModel {
    static let immersiveSpaceID = "PianoSpace"

    enum ImmersiveState { case closed, opening, open }

    let context = ModeContext()
    let coreMIDI = CoreMIDIInput()
    let bluetooth = BLEMIDIManager()
    let tracker = KeyboardTracker()
    let demo = DemoPlayer()
    let stage = ApresStage()
    let songStore = SongStore()
    let playalong: PlayalongStage

    /// The app's three modes, picked at the top of the home screen.
    enum Experience: String, CaseIterable, Identifiable {
        case painting = "Painting", playalong = "Playalong", practice = "Practice"
        var id: Self { self }
    }
    var experience = Experience(rawValue: UserDefaults.standard.string(forKey: "Experience") ?? "") ?? .painting {
        didSet { UserDefaults.standard.set(experience.rawValue, forKey: "Experience") }
    }

    var immersiveState: ImmersiveState = .closed
    var showKeyGuides = true
    private(set) var modeID: String = UserDefaults.standard.string(forKey: "VisualMode") ?? WaterfallMode.id
    private(set) var mode: (any VisualMode)?
    private(set) var lastEventText = "No MIDI yet"
    private(set) var sustainDown = false
    private(set) var heldNotes: Set<UInt8> = []

    /// Root of everything rendered in the immersive space.
    let sceneRoot = Entity()
    private let keyboardEntity = Entity()
    private let guides = KeyGuides()
    private let cursorRoot = Entity()
    @ObservationIgnored private var modeInstances: [String: any VisualMode] = [:]
    @ObservationIgnored var updateSubscription: EventSubscription?

    init() {
        playalong = PlayalongStage(store: songStore)
        sceneRoot.addChild(keyboardEntity)
        sceneRoot.addChild(cursorRoot)
        keyboardEntity.addChild(guides.root)
        keyboardEntity.addChild(stage.dark.piano)
        keyboardEntity.addChild(stage.notesLayer)
        keyboardEntity.addChild(playalong.root)
        playalong.geometry = tracker.geometry
        sceneRoot.addChild(stage.root)
        stage.keyboardEntity = keyboardEntity
        stage.geometry = tracker.geometry
        stage.dark.rebuild(for: tracker.geometry)
        stage.devicePose = { [tracker] in tracker.deviceTransform() }
        context.geometry = tracker.geometry
        guides.rebuild(for: context.geometry)

        coreMIDI.onEvent = { [weak self] event in self?.handle(event) }
        bluetooth.onEvent = { [weak self] event in self?.handle(event) }
        coreMIDI.start()
        bluetooth.start()
        loadSongs()
    }

    // MARK: Modes

    func selectMode(_ id: String) {
        guard let type = VisualModes.type(for: id) else { return }
        mode?.root.removeFromParent()
        let instance = modeInstances[id] ?? type.init(context: context)
        modeInstances[id] = instance
        keyboardEntity.addChild(instance.root)
        mode = instance
        modeID = id
        UserDefaults.standard.set(id, forKey: "VisualMode")
    }

    // MARK: MIDI

    func handle(_ event: MIDIEvent) {
        let now = CACurrentMediaTime()
        switch event {
        case let .noteOn(note, velocity):
            // The same piano can arrive via both CoreMIDI and direct Bluetooth; drop duplicates.
            guard heldNotes.insert(note).inserted else { return }
            tracker.noteOn(note)
            if playalong.isActive {
                playalong.noteOn(note, velocity: velocity)
                stage.dark.press(note, colour: UIColor(white: 0.75, alpha: 1))
            } else {
                stage.noteOn(note, velocity: velocity)
            }
        case let .noteOff(note):
            guard heldNotes.remove(note) != nil else { return }
            playalong.noteOff(note)
            stage.noteOff(note)
        case let .controlChange(controller, value) where controller == MIDIEvent.sustainController:
            playalong.pedal(controller, value: value)
            let down = value >= 64
            guard down != sustainDown else { return }
            sustainDown = down
        case let .controlChange(controller, value):
            playalong.pedal(controller, value: value)
            return
        }
        lastEventText = event.description
    }

    func toggleDemo() {
        if demo.isPlaying {
            demo.stop()
            for note in heldNotes { handle(.noteOff(note: note)) }
        } else if let song = context.selectedSong {
            demo.play(song) { [weak self] event in self?.handle(event) }
        }
    }

    /// Plays the selected piece into the app as if from the piano (handy in the Simulator).
    func togglePlayForMe() {
        if demo.isPlaying {
            demo.stop()
            for note in heldNotes { handle(.noteOff(note: note)) }
        } else if let score = stage.score {
            // Pick up from the chord the score is waiting on.
            let from = stage.currentStep?.time ?? score.notes.last?.time ?? 0
            let song = score.demoSong()
            let shifted = Song(title: song.title, notes: song.notes.filter { $0.start - 1 >= from - 0.001 }.map {
                SongNote(note: $0.note, velocity: $0.velocity, start: $0.start - from, duration: $0.duration, track: 0)
            }, trackCount: 1)
            demo.play(shifted) { [weak self] event in self?.handle(event) }
        }
    }

    // MARK: Songs

    func importSong(from url: URL) throws {
        let song = try songStore.importSong(from: url)
        context.songs.removeAll { $0.importedURL == song.importedURL }
        context.songs.insert(song, at: 0)
        context.selectedSongID = song.id
    }

    func removeSong(_ song: Song) {
        songStore.remove(song)
        guard songStore.error == nil else { return }
        context.songs.removeAll { $0.id == song.id }
    }

    private func loadSongs() {
        defer { context.selectedSongID = context.songs.first?.id }
        context.songs = songStore.importedSongs()
        guard let resources = Bundle.main.resourceURL,
              let enumerator = FileManager.default.enumerator(at: resources, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in enumerator where ["mid", "midi"].contains(url.pathExtension.lowercased()) {
            if let song = try? MIDIFileParser.load(url: url) { context.songs.append(song) }
        }
        // Your own first.
        context.songs.sort { ($0.importedURL == nil ? 1 : 0, $0.title) < ($1.importedURL == nil ? 1 : 0, $1.title) }
    }

    // MARK: Per-frame

    func update(deltaTime: Float) {
        let now = CACurrentMediaTime()
        if context.geometry != tracker.geometry {
            context.geometry = tracker.geometry
            stage.geometry = tracker.geometry
            playalong.geometry = tracker.geometry
            guides.rebuild(for: tracker.geometry)
            stage.dark.rebuild(for: tracker.geometry)
        }
        keyboardEntity.transform = Transform(matrix: tracker.keyboardTransform)
        keepBehindUI(sceneRoot)
        guides.root.isEnabled = tracker.isCalibrating || ((showKeyGuides || !tracker.isCalibrated) && !stage.darkRoom)
        updateCursors()
        stage.update(deltaTime: deltaTime, time: now)
        playalong.update(time: now)
    }

    /// Draw every model behind flat UI regardless of depth, so the sheet music (and windows) are
    /// never covered by the visuals rising off the keys. Visuals are created all over the place,
    /// so new ones are tagged here each frame rather than at every creation site.
    private static let behindUI = ModelSortGroupComponent(group: .planarUIAlwaysBehind, order: 0)

    private func keepBehindUI(_ entity: Entity) {
        if entity is ViewAttachmentEntity { return }
        if entity.components.has(ModelComponent.self), !entity.components.has(ModelSortGroupComponent.self) {
            entity.components.set(Self.behindUI)
        }
        for child in entity.children { keepBehindUI(child) }
    }

    /// Small spheres on fingertips and captured points while calibrating.
    private func updateCursors() {
        cursorRoot.isEnabled = tracker.isCalibrating
        guard tracker.isCalibrating else { return }
        let points = tracker.fingertips.map { ($0, UIColor.cyan, Float(0.004)) }
            + tracker.capturedPoints.map { ($0, UIColor.systemYellow, Float(0.008)) }
        while cursorRoot.children.count < points.count {
            cursorRoot.addChild(ModelEntity(mesh: .generateSphere(radius: 1), materials: [UnlitMaterial(color: .white)]))
        }
        for (index, child) in cursorRoot.children.enumerated() {
            guard let sphere = child as? ModelEntity else { continue }
            guard index < points.count else { sphere.isEnabled = false; continue }
            let (position, color, radius) = points[index]
            sphere.isEnabled = true
            sphere.position = position
            sphere.scale = .init(repeating: radius)
            sphere.model?.materials = [UnlitMaterial(color: color)]
        }
    }
}

import SwiftUI
import UniformTypeIdentifiers

/// Piano connection and keyboard placement, opened from the home screen's toolbar.
struct PianoSetupView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    var body: some View {
        Form {
            immersiveSection
            ConnectionSection()
            KeyboardSection()
        }
        .navigationTitle("Piano setup")
    }

    private var immersiveSection: some View {
        Section {
            Button {
                Task { await toggleImmersive() }
            } label: {
                Label(appModel.immersiveState == .open ? "Hide visuals" : "Show visuals over my piano",
                      systemImage: appModel.immersiveState == .open ? "eye.slash" : "visionpro")
            }
            .disabled(appModel.immersiveState == .opening)
            HStack {
                Text(appModel.lastEventText).monospacedDigit()
                Spacer()
                if appModel.sustainDown {
                    Label("Sustain", systemImage: "waveform.path").foregroundStyle(.orange)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func toggleImmersive() async {
        switch appModel.immersiveState {
        case .open:
            await dismissImmersiveSpace()
        case .closed:
            appModel.immersiveState = .opening
            switch await openImmersiveSpace(id: AppModel.immersiveSpaceID) {
            case .opened: break
            default: appModel.immersiveState = .closed
            }
        case .opening:
            break
        }
    }
}

// MARK: - Connection

private struct ConnectionSection: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let ble = appModel.bluetooth
        let midi = appModel.coreMIDI
        Section {
            Text(ble.status).font(.callout).foregroundStyle(.secondary)
            if let device = ble.connectedDevice {
                HStack {
                    Label(device.name, systemImage: "pianokeys").foregroundStyle(.green)
                    Spacer()
                    Button("Disconnect", role: .destructive) { ble.disconnect() }
                }
            }
            ForEach(ble.devices.filter { $0.id != ble.connectedDevice?.id }) { device in
                Button {
                    ble.connect(device)
                } label: {
                    HStack {
                        Label(device.name, systemImage: "pianokeys")
                        Spacer()
                        if ble.connectingID == device.id { ProgressView() }
                        else if device.rssi != 0 { Text("\(device.rssi) dBm").foregroundStyle(.secondary) }
                    }
                }
            }
            Button(ble.isScanning ? "Stop scanning" : "Scan for Bluetooth pianos",
                   systemImage: ble.isScanning ? "stop.circle" : "antenna.radiowaves.left.and.right") {
                ble.isScanning ? ble.stopScan() : ble.startScan()
            }
        } header: {
            Text("Bluetooth MIDI")
        } footer: {
            Text("On the FP-30X, make sure Bluetooth is on (the Bluetooth light is lit). Don't pair it in the Settings app; connect here instead.")
        }

        Section("Other MIDI inputs") {
            @Bindable var bindableMIDI = midi
            Picker("Listen to", selection: $bindableMIDI.selectedSourceID) {
                Text("All sources").tag(Optional<Int32>.none)
                ForEach(midi.sources) { source in
                    Text(source.name).tag(Optional(source.id))
                }
            }
            Text(midi.status).font(.callout).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Keyboard placement

private struct KeyboardSection: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace

    var body: some View {
        @Bindable var appModel = appModel
        @Bindable var tracker = appModel.tracker
        Section {
            Label(tracker.isCalibrated ? "Keyboard located" : "Keyboard not located yet",
                  systemImage: tracker.isCalibrated ? "checkmark.circle.fill" : "questionmark.circle")
                .foregroundStyle(tracker.isCalibrated ? .green : .orange)
            Text(tracker.status).font(.callout).foregroundStyle(.secondary)

            switch tracker.calibration {
            case .idle:
                Button("Auto-detect: play across the keyboard", systemImage: "wand.and.stars") {
                    tracker.beginAutoCalibration()
                    Task { await showVisuals() }
                }
                Button("Calibrate by marking A0 and C8", systemImage: "hand.pinch") {
                    tracker.beginManualCalibration()
                    Task { await showVisuals() }
                }
                if tracker.isCalibrated {
                    Button("Forget saved position", systemImage: "trash", role: .destructive) {
                        tracker.clearCalibration()
                    }
                }
            case let .auto(notes, lowest, highest, _):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Play single notes with one finger, spread from the low end to the high end of the keyboard. Lift your other hand off the keys. Calibration keeps listening until you tap Finish calibration.")
                    if let lowest, let highest {
                        Text("\(notes) different note\(notes == 1 ? "" : "s"), \(NoteName.name(lowest)) to \(NoteName.name(highest))")
                            .monospacedDigit()
                    } else {
                        Text("No notes yet")
                    }
                }
                CalibrationStopButtons()
            case .markLow:
                Text("Step 1 of 2: put your index fingertip on the middle of the lowest key (A0) and pinch your thumb to it, or just press A0.")
                CalibrationStopButtons()
            case .markHigh:
                Text("Step 2 of 2: now do the same on the highest key (C8).")
                CalibrationStopButtons()
            }

            Toggle("Show key outlines", isOn: $appModel.showKeyGuides)
            LabeledContent("Height nudge \(Int(tracker.offsetY * 1000)) mm") {
                Slider(value: $tracker.offsetY, in: -0.03...0.03, step: 0.001)
            }
            LabeledContent("Depth nudge \(Int(tracker.offsetZ * 1000)) mm") {
                Slider(value: $tracker.offsetZ, in: -0.05...0.05, step: 0.001)
            }
        } header: {
            Text("Keyboard placement")
        } footer: {
            Text("The position is saved with a world anchor, so it comes back next time you're in the same room.")
        }
    }

    /// Hand tracking only runs inside the immersive space, so calibrating opens it.
    private func showVisuals() async {
        guard appModel.immersiveState == .closed else { return }
        appModel.immersiveState = .opening
        switch await openImmersiveSpace(id: AppModel.immersiveSpaceID) {
        case .opened: break
        default:
            appModel.immersiveState = .closed
            appModel.tracker.cancelCalibration()
        }
    }
}

// MARK: - Modes

private struct ModeSection: View {
    @Environment(AppModel.self) private var appModel
    @State private var importing = false
    @State private var importError: String?

    var body: some View {
        @Bindable var context = appModel.context
        Section("Visual mode") {
            Picker("Mode", selection: Binding(get: { appModel.modeID }, set: { appModel.selectMode($0) })) {
                ForEach(VisualModes.all.map { ModeInfo(type: $0) }) { info in
                    Label(info.name, systemImage: info.image).tag(info.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()

            if let mode = appModel.mode {
                Text(type(of: mode).summary).font(.callout).foregroundStyle(.secondary)
                mode.makeControls()
                Button("Clear", systemImage: "eraser") { mode.reset() }
            }
        }

        Section {
            Picker("Song", selection: $context.selectedSongID) {
                ForEach(context.songs) { song in Text(song.title).tag(Optional(song.id)) }
            }
            Button("Import MIDI file…", systemImage: "square.and.arrow.down") { importing = true }
            Button(appModel.demo.isPlaying ? "Stop demo" : "Play song as demo input",
                   systemImage: appModel.demo.isPlaying ? "stop.fill" : "play.circle") {
                appModel.toggleDemo()
            }
            if let importError { Text(importError).foregroundStyle(.red).font(.callout) }
        } header: {
            Text("Songs")
        } footer: {
            Text("\"Learn a Song\" uses the selected song. The demo plays it into whatever mode is active, so you can try the visuals without the piano.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.midi]) { result in
            do {
                try appModel.importSong(from: try result.get())
                importError = nil
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}

@MainActor
private struct ModeInfo: Identifiable {
    let id: String
    let name: String
    let image: String
    init(type: any VisualMode.Type) {
        id = type.id
        name = type.displayName
        image = type.systemImage
    }
}

// MARK: - Stopping calibration

/// Finish / Cancel for calibration. Shown in Piano setup and, while calibrating, under the home window,
/// so there's always a way to stop even after the setup sheet is closed.
struct CalibrationStopButtons: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let tracker = appModel.tracker
        HStack(spacing: 12) {
            if case .auto = tracker.calibration {
                Button("Finish calibration", systemImage: "stop.circle.fill") { tracker.stopCalibration() }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
            Button("Cancel calibration", systemImage: "xmark") { tracker.cancelCalibration() }
                .buttonStyle(.bordered)
        }
    }
}

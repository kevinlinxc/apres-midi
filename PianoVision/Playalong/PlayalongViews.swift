import SwiftUI
import UniformTypeIdentifiers

/// Home screen, Playalong: pick or import a MIDI file, play along, and find your recordings.
struct PlayalongHome: View {
    /// Opens the visuals and the pill, and steps the home window aside.
    let play: (Song) -> Void

    @Environment(AppModel.self) private var appModel
    @State private var importing = false
    @State private var importError: String?
    @State private var takeToDelete: SongStore.Take?

    var body: some View {
        @Bindable var appModel = appModel
        @Bindable var playalong = appModel.playalong
        @Bindable var stage = appModel.stage
        let songs = appModel.context
        let store = appModel.songStore

        VStack(alignment: .leading, spacing: 24) {
            HomeCarousel("Music") {
                HomeCard(title: "Import MIDI file", subtitle: "From Files", image: "square.and.arrow.down", selected: false) {
                    importing = true
                }
                ForEach(songs.songs) { song in
                    HomeCard(title: song.title, subtitle: "\(Self.length(song)) · \(Int(song.mainBPM.rounded())) BPM",
                             image: "pianokeys", selected: songs.selectedSong?.id == song.id) {
                        songs.selectedSongID = song.id
                    }
                    .contextMenu {
                        if song.importedURL != nil {
                            Button("Remove", systemImage: "trash", role: .destructive) { appModel.removeSong(song) }
                        }
                    }
                }
            }
            if let importError { Text(importError).foregroundStyle(.red).font(.callout) }

            VStack(spacing: 18) {
                HStack(spacing: 14) {
                    Toggle("Wait for me", isOn: $playalong.waitForMe)
                    Toggle("Dark room", isOn: $stage.darkRoom)
                }
                .toggleStyle(.button)
                Button {
                    if playalong.isActive {
                        playalong.close()
                    } else if let song = songs.selectedSong {
                        play(song)
                    }
                } label: {
                    Label(playalong.isActive ? "Stop" : "Play along", systemImage: playalong.isActive ? "stop.fill" : "play.fill")
                        .font(.title2.weight(.semibold))
                        .padding(.horizontal, 36).padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .disabled(songs.selectedSong == nil)
            }
            .frame(maxWidth: .infinity)

            if !store.takes.isEmpty { recordings(store) }
            if let error = store.error { Text(error).foregroundStyle(.red).font(.callout) }
        }
        .onAppear { store.refreshTakes() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.midi]) { result in
            do {
                try appModel.importSong(from: try result.get())
                importError = nil
            } catch {
                importError = error.localizedDescription
            }
        }
        .confirmationDialog("Delete this recording?", isPresented: Binding(get: { takeToDelete != nil }, set: { if !$0 { takeToDelete = nil } }),
                            titleVisibility: .visible, presenting: takeToDelete) { take in
            Button("Delete", role: .destructive) { store.delete(take) }
        } message: { Text($0.title) }
    }

    private func recordings(_ store: SongStore) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recordings").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            LazyVStack(spacing: 10) {
                ForEach(store.takes) { take in
                    HStack(spacing: 14) {
                        Text(take.title).lineLimit(1)
                        Spacer()
                        ShareLink(item: take.url)
                        Button("Delete", systemImage: "trash", role: .destructive) { takeToDelete = take }
                    }
                    .labelStyle(.iconOnly)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(.white.opacity(0.06), in: .rect(cornerRadius: 20))
                }
            }
        }
    }

    private static func length(_ song: Song) -> String {
        Duration.seconds(song.length).formatted(.time(pattern: .minuteSecond))
    }
}

/// Playalong's controls: leave, play or pause, restart, and the tempo.
struct PlayalongPill: View {
    static let windowID = "playalong-pill"

    @Environment(AppModel.self) private var appModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    var body: some View {
        @Bindable var playalong = appModel.playalong
        @Bindable var stage = appModel.stage
        HStack(spacing: 0) {
            button("Back", "chevron.backward") { Task { await exit() } }
            divider
            button(playalong.phase == .playing ? "Pause" : "Play",
                   playalong.phase == .playing ? "pause.fill" : "play.fill") { playalong.togglePlaying() }
            button("Restart", "arrow.counterclockwise") { playalong.restart() }
            divider
            button("Slower", "minus") { playalong.bpm -= 1 }
                .buttonRepeatBehavior(.enabled)
            Menu {
                ForEach([100, 90, 75, 60, 50], id: \.self) { percent in
                    let bpm = Int((Double(playalong.originalBPM) * Double(percent) / 100).rounded())
                    Button("\(percent)% · \(bpm) BPM") { playalong.bpm = bpm }
                }
            } label: {
                VStack(spacing: 0) {
                    Text("\(playalong.bpm)").monospacedDigit()
                    Text("BPM").font(.caption2).foregroundStyle(.secondary)
                }
                .frame(width: 52)
                .padding(.vertical, 8)
                .contentShape(.rect)
            }
            .accessibilityLabel("Tempo, \(playalong.bpm) BPM")
            button("Faster", "plus") { playalong.bpm += 1 }
                .buttonRepeatBehavior(.enabled)
            divider
            HStack(spacing: 8) {
                Circle().fill(playalong.phase == .playing ? Color.red : .secondary.opacity(0.4)).frame(width: 10, height: 10)
                    .accessibilityLabel(playalong.phase == .playing ? "Recording" : "Not recording")
                Text("\(playalong.hits) / \(playalong.noteTotal)").monospacedDigit()
            }
            .padding(.leading, 16).padding(.trailing, 24)
        }
        .font(.headline)
        .buttonStyle(.plain)
        .glassBackgroundEffect(in: .capsule)
        .contextMenu {
            Toggle("Wait for me", isOn: $playalong.waitForMe)
            Toggle("Dark room", isOn: $stage.darkRoom)
        }
        .onAppear {
            // visionOS reopens the last window on launch: don't leave a lone pill.
            if !appModel.playalong.isActive {
                openWindow(id: "home")
                dismissWindow(id: Self.windowID)
            }
        }
    }

    private var divider: some View { Divider().frame(height: 26) }

    private func button(_ title: String, _ image: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .frame(width: 24)
                .padding(.horizontal, 16).padding(.vertical, 16)
                .contentShape(.rect)
        }
        .hoverEffect()
        .accessibilityLabel(title)
    }

    private func exit() async {
        appModel.playalong.close()
        openWindow(id: "home")
        if appModel.immersiveState == .open { await dismissImmersiveSpace() }
        dismissWindow(id: Self.windowID)
    }
}

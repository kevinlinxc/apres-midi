import SwiftUI

/// Pick a painting, pick a piece, press Play.
struct ApresHomeView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var showingSetup = false

    var body: some View {
        @Bindable var stage = appModel.stage
        let busy = stage.phase == .playing || stage.phase == .loading

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Après-midi")
                        .font(.custom("Didot", size: 76).italic())
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)

                    carousel("Painting") {
                        ForEach(ApresPainting.all) { painting in
                            PaintingCard(painting: painting, selected: stage.painting == painting) {
                                stage.painting = painting
                            }
                        }
                    }
                    .disabled(busy)

                    carousel("Music") {
                        ForEach(ApresSong.all) { song in
                            SongCard(song: song, selected: stage.song == song) { stage.song = song }
                        }
                    }
                    .disabled(busy)

                    controls(stage)
                        .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 44)
                .padding(.bottom, 36)
            }
            .task { await autoplayForTesting() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Piano setup", systemImage: "pianokeys") { showingSetup = true }
                }
            }
            .sheet(isPresented: $showingSetup) {
                NavigationStack {
                    PianoSetupView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { showingSetup = false } }
                        }
                }
                .frame(minWidth: 640, minHeight: 760)
            }
        }
    }

    private func carousel(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) { content() }.padding(.vertical, 10).padding(.horizontal, 4)
            }
            .scrollClipDisabled()
        }
    }

    @ViewBuilder
    private func controls(_ stage: ApresStage) -> some View {
        @Bindable var stage = stage
        VStack(spacing: 18) {
            switch stage.phase {
            case .idle, .finished:
                HStack(spacing: 14) {
                    Toggle("Show sheet music", isOn: $stage.showSheetMusic)
                    Toggle("Dark room", isOn: $stage.darkRoom)
                }
                .toggleStyle(.button)
                Picker("Flight", selection: $stage.flightStyle) {
                    ForEach(FlightStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                Picker("Brush", selection: $stage.brushBody) {
                    ForEach(BrushBody.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                Picker("Trail", selection: $stage.accent) {
                    ForEach(Accent.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                if stage.phase == .finished {
                    Text("Finished: \(stage.painting.title)").font(.headline)
                }
                Button {
                    Task { await play() }
                } label: {
                    Label(stage.phase == .finished ? "Play again" : "Play", systemImage: "play.fill")
                        .font(.title2.weight(.semibold))
                        .padding(.horizontal, 36).padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                if let error = stage.loadError { Text(error).foregroundStyle(.red).font(.callout) }
            case .loading:
                ProgressView()
            case .playing:
                ProgressView(value: Double(stage.notesPlayed), total: Double(max(stage.totalNotes, 1))) {
                    Text("\(stage.notesPlayed) of \(stage.totalNotes) notes")
                        .font(.callout.monospacedDigit())
                }
                .frame(maxWidth: 520)
                HStack(spacing: 16) {
                    Toggle("Sheet music", isOn: $stage.showSheetMusic).toggleStyle(.button)
                    Toggle("Dark room", isOn: $stage.darkRoom).toggleStyle(.button)
                    Button(appModel.demo.isPlaying ? "Stop playing for me" : "Play it for me",
                           systemImage: appModel.demo.isPlaying ? "stop.fill" : "wand.and.stars") {
                        appModel.togglePlayForMe()
                    }
                    Button("Stop", systemImage: "xmark") {
                        appModel.demo.stop()
                        stage.stop()
                    }
                }
            }
        }
    }

    /// `-autoplay [painting-id] [song-id]` on launch starts straight away and plays the piece by
    /// itself: for checking the visuals in the Simulator without tapping through the window.
    private func autoplayForTesting() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-autoplay") else { return }
        let rest = args.dropFirst(i + 1)
        if let p = ApresPainting.all.first(where: { rest.contains($0.id) }) { appModel.stage.painting = p }
        if let s = ApresSong.all.first(where: { rest.contains($0.id) }) { appModel.stage.song = s }
        if args.contains("-raisekeys") { appModel.tracker.placeUncalibrated(at: [-0.6, 1.2, -0.75]) }
        if args.contains("-nosheet") { appModel.stage.showSheetMusic = false }
        if args.contains("-dark") { appModel.stage.darkRoom = true }
        if let f = args.firstIndex(of: "-flight"), f + 1 < args.count, let style = FlightStyle(rawValue: args[f + 1]) {
            appModel.stage.flightStyle = style
        }
        if let f = args.firstIndex(of: "-body"), f + 1 < args.count, let body = BrushBody(rawValue: args[f + 1]) {
            appModel.stage.brushBody = body
        }
        if let f = args.firstIndex(of: "-accent"), f + 1 < args.count, let accent = Accent(rawValue: args[f + 1]) {
            appModel.stage.accent = accent
        }
        try? await Task.sleep(for: .seconds(1))
        await play()
        try? await Task.sleep(for: .seconds(1))
        appModel.togglePlayForMe()
        // For screenshots of the scene alone.
        if args.contains("-hidewindow") { dismissWindow(id: "home") }
    }

    private func play() async {
        if appModel.immersiveState != .open {
            appModel.immersiveState = .opening
            switch await openImmersiveSpace(id: AppModel.immersiveSpaceID) {
            case .opened: break
            default:
                appModel.immersiveState = .closed
                return
            }
        }
        await appModel.stage.start()
    }
}

private struct PaintingCard: View {
    let painting: ApresPainting
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Group {
                    if let image = painting.thumbnail {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Color.gray.opacity(0.3)
                    }
                }
                .frame(width: 280, height: 200)
                .clipShape(.rect(cornerRadius: 18))
                .overlay {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(selected ? Color.white : .clear, lineWidth: 4)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(painting.title).font(.headline)
                    Text("\(painting.artist), \(painting.year)").font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }
            .padding(12)
            .background(selected ? AnyShapeStyle(.white.opacity(0.12)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 26))
            .scaleEffect(selected ? 1.0 : 0.96)
            .animation(.spring(duration: 0.3), value: selected)
        }
        .buttonStyle(.plain)
        .buttonBorderShape(.roundedRectangle(radius: 26))
        .hoverEffect()
    }
}

private struct SongCard: View {
    let song: ApresSong
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: song.lastBar == nil ? "music.note" : "music.note.list")
                    .font(.title)
                    .frame(width: 56, height: 56)
                    .background(.white.opacity(selected ? 0.25 : 0.1), in: .circle)
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.title).font(.headline)
                    Text(song.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(width: 330, height: 110)
            .background(.white.opacity(selected ? 0.18 : 0.06), in: .rect(cornerRadius: 24))
            .overlay {
                RoundedRectangle(cornerRadius: 24).strokeBorder(selected ? Color.white : .clear, lineWidth: 3)
            }
            .scaleEffect(selected ? 1.0 : 0.97)
            .animation(.spring(duration: 0.3), value: selected)
        }
        .buttonStyle(.plain)
        .buttonBorderShape(.roundedRectangle(radius: 24))
        .hoverEffect()
    }
}

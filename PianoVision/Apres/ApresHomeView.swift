import SwiftUI

/// Pick a mode, then what to play in it.
struct ApresHomeView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @State private var showingSetup = false

    var body: some View {
        @Bindable var appModel = appModel
        let stage = appModel.stage
        let busy = stage.phase == .playing || stage.phase == .loading

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Après-midi")
                        .font(.custom("Didot", size: 76).italic())
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)

                    Picker("Mode", selection: $appModel.experience) {
                        ForEach(AppModel.Experience.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                    .disabled(busy || appModel.playalong.isActive)

                    switch appModel.experience {
                    case .painting:
                        HomeCarousel("Painting") {
                            ForEach(ApresPainting.all) { painting in
                                PaintingCard(painting: painting, selected: stage.painting == painting) {
                                    stage.painting = painting
                                }
                            }
                        }
                        .disabled(busy)
                        pieces(stage)
                            .disabled(busy)
                        controls(stage)
                            .frame(maxWidth: .infinity)
                    case .playalong:
                        PlayalongHome { song in Task { await playAlong(song) } }
                    case .practice:
                        pieces(stage)
                        Button {
                            openWindow(id: PracticeView.windowID)
                            dismissWindow(id: "home")
                        } label: {
                            Label("Open sheet music", systemImage: "book.pages")
                                .font(.title2.weight(.semibold))
                                .padding(.horizontal, 36).padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 44)
                .padding(.bottom, 36)
            }
            .task { await autoplayForTesting() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Piano setup", systemImage: "pianokeys") { showingSetup = true }
                }
                if appModel.tracker.isCalibrating {
                    ToolbarItem(placement: .bottomOrnament) {
                        HStack(spacing: 16) {
                            Label("Calibrating keyboard", systemImage: "wand.and.stars").foregroundStyle(.secondary)
                            CalibrationStopButtons()
                        }
                    }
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

    private func pieces(_ stage: ApresStage) -> some View {
        HomeCarousel("Music") {
            ForEach(ApresSong.all) { song in
                HomeCard(title: song.title, subtitle: song.subtitle, image: song.lastBar == nil ? "music.note" : "music.note.list",
                         selected: stage.song == song) { stage.song = song }
            }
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

    private func openVisuals() async -> Bool {
        if appModel.immersiveState == .open { return true }
        appModel.immersiveState = .opening
        if case .opened = await openImmersiveSpace(id: AppModel.immersiveSpaceID) { return true }
        appModel.immersiveState = .closed
        return false
    }

    private func playAlong(_ song: Song) async {
        guard await openVisuals() else { return }
        appModel.stage.canvasRoot.isEnabled = false   // a finished painting stays up otherwise
        appModel.playalong.open(song)
        openWindow(id: PlayalongPill.windowID)
        dismissWindow(id: "home")
    }

    private func play() async {
        guard await openVisuals() else { return }
        await appModel.stage.start()
        // Step aside for the painting: collapse into the pill on the left.
        if appModel.stage.phase == .playing {
            openWindow(id: PlaybackPill.windowID)
            dismissWindow(id: "home")
        }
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

/// A titled row of cards to pick from.
struct HomeCarousel<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) { content }.padding(.vertical, 10).padding(.horizontal, 4)
            }
            .scrollClipDisabled()
        }
    }
}

struct HomeCard: View {
    let title: String
    let subtitle: String
    let image: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: image)
                    .font(.title)
                    .frame(width: 56, height: 56)
                    .background(.white.opacity(selected ? 0.25 : 0.1), in: .circle)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).lineLimit(2)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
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

/// While a piece is playing the home window steps aside and this small pill sits to its left.
/// Tap it to stop playback and bring the home window back; long-press for the playing options.
struct PlaybackPill: View {
    static let windowID = "pill"

    @Environment(AppModel.self) private var appModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    var body: some View {
        @Bindable var stage = appModel.stage
        HStack(spacing: 0) {
            Button { Task { await exitPlayback() } } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.backward")
                    if stage.phase == .finished {
                        Text("Finished")
                    } else {
                        Text("\(stage.notesPlayed) / \(stage.totalNotes)").monospacedDigit()
                    }
                }
                .padding(.leading, 22).padding(.trailing, 16).padding(.vertical, 14)
                .contentShape(.rect)
            }
            .hoverEffect()
            Divider().frame(height: 26)
            Button { Task { await restart() } } label: {
                Image(systemName: "arrow.counterclockwise")
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .contentShape(.rect)
            }
            .hoverEffect()
            .disabled(stage.phase == .loading)
            .accessibilityLabel("Restart")
            Divider().frame(height: 26)
            // Everything on or off: the dark room (black surroundings and drawn keys) and all the
            // visuals (notes, sheet music, canvas). Off leaves just your real piano.
            Button {
                stage.visualsHidden.toggle()
                stage.darkRoom = !stage.visualsHidden
            } label: {
                Image(systemName: stage.visualsHidden ? "eye.slash" : "eye.fill")
                    .foregroundStyle(stage.visualsHidden ? Color.primary : Color.yellow)
                    .padding(.leading, 16).padding(.trailing, 22).padding(.vertical, 14)
                    .contentShape(.rect)
            }
            .hoverEffect()
            .accessibilityLabel(stage.visualsHidden ? "Show visuals" : "Hide visuals")
        }
        .font(.headline)
        .buttonStyle(.plain)
        .glassBackgroundEffect(in: .capsule)
        .onAppear {
            // visionOS reopens the last window on launch; if that's the pill with nothing
            // playing, go back to the home window instead of leaving a lone pill.
            if appModel.stage.phase == .idle {
                openWindow(id: "home")
                dismissWindow(id: Self.windowID)
            }
        }
        .contextMenu {
            Toggle("Sheet music", isOn: $stage.showSheetMusic)
            if stage.sheetPlaced {
                Button("Bring sheet music back", systemImage: "arrow.uturn.backward") { stage.resetSheetPlacement() }
            }
            Button(appModel.demo.isPlaying ? "Stop playing for me" : "Play it for me",
                   systemImage: appModel.demo.isPlaying ? "stop.fill" : "wand.and.stars") {
                appModel.togglePlayForMe()
            }
        }
    }

    /// From the top: a blank canvas and the sheet music back at the first bar.
    private func restart() async {
        if appModel.demo.isPlaying { appModel.togglePlayForMe() }  // also lifts any held notes
        appModel.stage.stop()
        await appModel.stage.start()
    }

    /// Leaving play mode closes the visuals too, so they aren't left on ("Hide visuals" in
    /// Piano setup); Play opens them again.
    private func exitPlayback() async {
        appModel.demo.stop()
        appModel.stage.stop()
        openWindow(id: "home")
        if appModel.immersiveState == .open { await dismissImmersiveSpace() }
        dismissWindow(id: Self.windowID)
    }
}

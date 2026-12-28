import SwiftUI

/// A ribbon of engraved music on frosted glass. It scrolls so the chord you're on sits just past a
/// fixed playhead.
struct SheetMusicView: View {
    let stage: ApresStage
    static let size = CGSize(width: 1100, height: 260)
    private static let playheadX = size.width * 0.3

    var body: some View {
        if let score = stage.score {
            ZStack(alignment: .topLeading) {
                // In the dark room the music is drawn in light on smoked glass.
                ribbon(score)
                    .colorInvert()
                    .opacity(stage.darkRoom ? 0.85 : 0)
                ribbon(score)
                    .opacity(stage.darkRoom ? 0 : 1)
                playhead
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                                       .init(color: .black, location: 0.93), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .background(stage.darkRoom ? Color.black.opacity(0.35) : Color.white.opacity(0.55), in: .rect(cornerRadius: 30))
            .clipShape(.rect(cornerRadius: 30))
        }
    }

    private var playhead: some View {
        ZStack {
            Capsule().fill(Color(red: 0.25, green: 0.5, blue: 1).opacity(0.18)).frame(width: 16)
            Capsule().fill(Color(red: 0.2, green: 0.45, blue: 0.95).opacity(0.85)).frame(width: 3)
        }
        .frame(height: Self.size.height - 36)
        .offset(x: Self.playheadX - 8, y: 18)
        .allowsHitTesting(false)
    }

    private func ribbon(_ score: Score) -> some View {
        let scale = (Self.size.height - 30) / score.heightPx
        let offset = Self.playheadX + 14 - focusX(score) * scale
        let visible = (-offset / scale - 300)...((Self.size.width - offset) / scale + 300)

        return ZStack(alignment: .topLeading) {
            ForEach(Array(score.tileWidths.enumerated()), id: \.offset) { index, width in
                let start = Double(score.tileWidths.prefix(index).reduce(0, +))
                if start < score.widthPx, visible.overlaps(start...(start + Double(width))) {
                    TileImage(score: score, index: index)
                        .frame(width: CGFloat(width) * scale, height: score.heightPx * scale)
                        .offset(x: start * scale)
                }
            }
        }
        .frame(width: score.widthPx * scale, height: score.heightPx * scale, alignment: .topLeading)
        .clipped()
        .offset(x: offset, y: 15)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .animation(.easeInOut(duration: 0.4), value: stage.stepIndex)
    }

    private func focusX(_ score: Score) -> Double {
        guard let step = stage.currentStep else { return score.notes.last.map { $0.x + 40 } ?? 0 }
        return step.noteIndices.map { score.notes[$0].x }.min() ?? 0
    }
}

/// Tiles are big, so load each one off the main thread the first time it's needed.
private struct TileImage: View {
    let score: Score
    let index: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable() } else { Color.clear }
        }
        .task(id: "\(score.folder.path)-\(index)") {
            let score = score, index = index
            image = await Task.detached { score.tileImage(index)?.preparingForDisplay() }.value
        }
    }
}

// MARK: - Practice mode

/// Practice: no visuals, just the printed pages of the selected piece. Swipe (pinch and drag)
/// left or right to turn the page.
struct PracticeView: View {
    static let windowID = "practice"

    @Environment(AppModel.self) private var appModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @State private var page = 0

    var body: some View {
        let song = appModel.stage.song
        let pages = song.pageURLs
        TabView(selection: $page) {
            ForEach(pages.indices, id: \.self) { index in
                PageImage(url: pages[index]).tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color.white)
        .overlay {
            if pages.isEmpty { Text("No pages for \(song.title)").foregroundStyle(.black) }
        }
        .ornament(attachmentAnchor: .scene(.bottom), contentAlignment: .top) {
            HStack(spacing: 18) {
                Button("Done", systemImage: "chevron.backward") {
                    openWindow(id: "home")
                    dismissWindow(id: Self.windowID)
                }
                Divider().frame(height: 26)
                Button("Previous page", systemImage: "chevron.left") { withAnimation { page -= 1 } }
                    .labelStyle(.iconOnly)
                    .disabled(page == 0)
                Text("\(song.title) · page \(min(page + 1, max(pages.count, 1))) of \(pages.count)")
                    .monospacedDigit()
                Button("Next page", systemImage: "chevron.right") { withAnimation { page += 1 } }
                    .labelStyle(.iconOnly)
                    .disabled(page >= pages.count - 1)
            }
            .padding(.horizontal, 22).padding(.vertical, 12)
            .glassBackgroundEffect(in: .capsule)
        }
        .task {
            // No visuals in practice: close the immersive space so you see your real piano.
            if appModel.immersiveState == .open { await dismissImmersiveSpace() }
        }
    }
}

private struct PageImage: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Color.white
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white)
        .task(id: url) {
            let url = url
            image = await Task.detached { UIImage(contentsOfFile: url.path)?.preparingForDisplay() }.value
        }
    }
}

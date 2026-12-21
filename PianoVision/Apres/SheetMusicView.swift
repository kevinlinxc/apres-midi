import SwiftUI

/// A ribbon of engraved music that scrolls so the notes you need to play next sit near the left
/// third. Played notes take their paint colour; the notes you're waiting on glow gold.
struct SheetMusicView: View {
    let stage: ApresStage
    static let size = CGSize(width: 1100, height: 280)

    var body: some View {
        if let score = stage.score {
            ribbon(score)
                .frame(width: Self.size.width, height: Self.size.height)
                .background(Color(red: 0.98, green: 0.96, blue: 0.9).opacity(0.94), in: .rect(cornerRadius: 28))
                .clipShape(.rect(cornerRadius: 28))
        }
    }

    private func ribbon(_ score: Score) -> some View {
        let scale = (Self.size.height - 40) / score.heightPx
        let focusX = focusX(score)
        let offset = Self.size.width * 0.32 - focusX * scale
        let visible = (-offset / scale - 200)...((Self.size.width - offset) / scale + 200)
        let step = stage.currentStep
        let waiting = Set(step?.noteIndices ?? [])
        let played = stage.playedNotes

        return ZStack(alignment: .topLeading) {
            // Tiles of the engraving that are on screen.
            ForEach(Array(score.tileWidths.enumerated()), id: \.offset) { index, width in
                let start = Double(score.tileWidths.prefix(index).reduce(0, +))
                if start < score.widthPx, visible.overlaps(start...(start + Double(width))) {
                    TileImage(score: score, index: index)
                        .frame(width: CGFloat(width) * scale, height: score.heightPx * scale)
                        .offset(x: start * scale)
                }
            }
            Canvas { context, _ in
                for (index, note) in score.notes.enumerated() where visible.contains(note.x) {
                    let centre = CGPoint(x: note.x * scale, y: note.y * scale)
                    if waiting.contains(index) {
                        let r = 13.0
                        context.fill(Path(ellipseIn: CGRect(x: centre.x - r * 1.6, y: centre.y - r * 1.6, width: r * 3.2, height: r * 3.2)),
                                     with: .color(.yellow.opacity(0.22)))
                        context.stroke(Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2)),
                                       with: .color(Color(red: 0.95, green: 0.68, blue: 0.1)), lineWidth: 3)
                    } else if played.contains(index), index < stage.noteColours.count {
                        let r = 8.0
                        context.fill(Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2)),
                                     with: .color(stage.noteColours[index].opacity(0.75)))
                    }
                }
            }
            .frame(width: score.widthPx * scale, height: score.heightPx * scale)
            .allowsHitTesting(false)
        }
        .frame(width: score.widthPx * scale, height: score.heightPx * scale, alignment: .topLeading)
        .clipped()
        .offset(x: offset, y: 20)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .animation(.easeInOut(duration: 0.45), value: stage.stepIndex)
    }

    private func focusX(_ score: Score) -> Double {
        guard let step = stage.currentStep else { return score.notes.last?.x ?? 0 }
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

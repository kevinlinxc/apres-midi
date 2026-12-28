import Foundation
import UIKit

/// The paintings and songs you can pick on the home screen, and the data files behind them
/// (made by tools/paint_plan.py and tools/build_scores.py).
struct ApresPainting: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let year: String

    static let all: [ApresPainting] = [
        ApresPainting(id: "water-lilies", title: "Water Lilies", artist: "Claude Monet", year: "1906"),
        ApresPainting(id: "impression-sunrise", title: "Impression, Sunrise", artist: "Claude Monet", year: "1872"),
    ]

    var folder: URL? { Bundle.main.resourceURL?.appending(path: "ApresData/Paintings/\(id)") }
    var thumbnail: UIImage? { folder.flatMap { UIImage(contentsOfFile: $0.appending(path: "thumb.jpg").path) } }
    var finishedImage: UIImage? { folder.flatMap { UIImage(contentsOfFile: $0.appending(path: "painting.jpg").path) } }
}

struct ApresSong: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let scoreID: String
    /// Stop after this bar (Clair de Lune's first 40% ends at bar 26, before *Un poco mosso*).
    let lastBar: Int?

    /// Printed pages for practice mode (page-1.png, page-2.png, ... from tools/build_pages.py).
    var pageURLs: [URL] {
        guard let folder = Bundle.main.resourceURL?.appending(path: "ApresData/Scores/\(scoreID)"),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        let pages = files.compactMap { url -> (Int, URL)? in
            let name = url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("page-"), let n = Int(name.dropFirst(5)) else { return nil }
            return (n, url)
        }
        return pages.sorted { $0.0 < $1.0 }.map(\.1)
    }

    static let all: [ApresSong] = [
        ApresSong(id: "clair-de-lune", title: "Clair de Lune", subtitle: "Debussy · full piece", scoreID: "clair-de-lune", lastBar: nil),
        ApresSong(id: "clair-de-lune-40", title: "Clair de Lune, first 40%", subtitle: "Debussy · to the end of the rolled chords, bar 26", scoreID: "clair-de-lune", lastBar: 26),
        ApresSong(id: "arabesque-1", title: "Arabesque No. 1", subtitle: "Debussy · E major", scoreID: "arabesque-1", lastBar: nil),
    ]
}

// MARK: - Score

/// One note to play, with where it's drawn on the engraved ribbon of sheet music.
struct ScoreNote: Decodable, Hashable {
    let midi: UInt8
    let beat: Double
    let time: Double
    let duration: Double
    let bar: Int
    let x: Double
    let y: Double
}

/// Notes that start together: the song waits until you've played all of them.
struct ScoreStep {
    let time: Double
    let noteIndices: [Int]
}

struct Score {
    let title: String
    let notes: [ScoreNote]
    let steps: [ScoreStep]
    let tileWidths: [Int]
    let heightPx: Double
    /// Ribbon width in pixels, cut at the last bar when the song stops early.
    let widthPx: Double
    let folder: URL

    private struct File: Decodable {
        let title: String
        let heightPx: Double
        let widthPx: Double
        let tiles: [Int]
        let notes: [ScoreNote]
    }

    static func load(_ song: ApresSong) throws -> Score {
        guard let folder = Bundle.main.resourceURL?.appending(path: "ApresData/Scores/\(song.scoreID)") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: folder.appending(path: "score.json")))
        var notes = file.notes.filter { $0.midi >= 21 && $0.midi <= 108 }
        var width = file.widthPx
        if let lastBar = song.lastBar {
            let nextBarX = notes.filter { $0.bar == lastBar + 1 }.map(\.x).min()
            notes = notes.filter { $0.bar <= lastBar }
            if let nextBarX { width = min(width, nextBarX - 45) }
        }
        notes.sort { ($0.time, $0.midi) < ($1.time, $1.midi) }
        var steps: [ScoreStep] = []
        var current: [Int] = []
        for (index, note) in notes.enumerated() {
            if let first = current.first, abs(notes[first].beat - note.beat) > 1e-6 {
                steps.append(ScoreStep(time: notes[first].time, noteIndices: current))
                current = []
            }
            current.append(index)
        }
        if let first = current.first { steps.append(ScoreStep(time: notes[first].time, noteIndices: current)) }
        return Score(title: song.title, notes: notes, steps: steps, tileWidths: file.tiles,
                     heightPx: file.heightPx, widthPx: width, folder: folder)
    }

    func tileImage(_ index: Int) -> UIImage? {
        UIImage(contentsOfFile: folder.appending(path: "strip-\(index).png").path)
    }

    /// The song as plain MIDI-style notes, for "Play it for me". A key can't be struck again while
    /// it's still held, so each note ends just before the next note on the same key.
    func demoSong() -> Song {
        var nextStart: [UInt8: Double] = [:]
        var result: [SongNote] = []
        for note in notes.reversed() {
            var end = note.time + max(note.duration, 0.12)
            if let next = nextStart[note.midi] { end = min(end, next - 0.03) }
            nextStart[note.midi] = note.time
            result.append(SongNote(note: note.midi, velocity: 70, start: note.time + 1.0,
                                   duration: max(end - note.time, 0.05), track: 0))
        }
        return Song(title: title, notes: result.reversed(), trackCount: 1)
    }
}

// MARK: - Painting plan

/// A brush stroke on the planning canvas (pixels, origin top-left).
struct PlannedStroke {
    let layer: Int
    let width: Float
    let color: SIMD3<Float>   // 0...1
    let alpha: Float
    let points: [SIMD2<Float>]
}

struct PaintingPlan {
    let size: SIMD2<Float>
    let ground: SIMD3<Float>
    /// Paint colours from dark to light, each with its strokes in painting order.
    let palette: [(color: SIMD3<Float>, strokes: [PlannedStroke])]

    static func load(_ painting: ApresPainting) throws -> PaintingPlan {
        guard let url = painting.folder?.appending(path: "plan.json") else { throw CocoaError(.fileNoSuchFile) }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        let size = object["size"] as? [Double] ?? [900, 700]
        let ground = object["ground"] as? [Double] ?? [200, 200, 200]
        let palette = (object["palette"] as? [[String: Any]] ?? []).map { entry -> (SIMD3<Float>, [PlannedStroke]) in
            let rgb = entry["rgb"] as? [Double] ?? [0, 0, 0]
            let strokes = (entry["strokes"] as? [[Double]] ?? []).compactMap { raw -> PlannedStroke? in
                guard raw.count >= 8 else { return nil }
                var points: [SIMD2<Float>] = []
                var i = 6
                while i + 1 < raw.count {
                    points.append([Float(raw[i]), Float(raw[i + 1])]); i += 2
                }
                return PlannedStroke(layer: Int(raw[0]), width: Float(raw[1]),
                                     color: [Float(raw[2]) / 255, Float(raw[3]) / 255, Float(raw[4]) / 255],
                                     alpha: Float(raw[5]), points: points)
            }
            return ([Float(rgb[0]) / 255, Float(rgb[1]) / 255, Float(rgb[2]) / 255], strokes)
        }
        return PaintingPlan(size: [Float(size[0]), Float(size[1])],
                            ground: [Float(ground[0]) / 255, Float(ground[1]) / 255, Float(ground[2]) / 255],
                            palette: palette.map { (color: $0.0, strokes: $0.1) })
    }
}

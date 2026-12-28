import Foundation
import Observation

/// The MIDI files playalong mode keeps in the app's Documents folder (also visible in the Files
/// app): songs you import, and a recording of each time you play.
@MainActor
@Observable
final class SongStore {
    struct Take: Identifiable, Hashable {
        let url: URL
        let date: Date
        var id: URL { url }
        var title: String { url.deletingPathExtension().lastPathComponent }
    }

    private(set) var takes: [Take] = []
    private(set) var error: String?

    @ObservationIgnored private let songsFolder = URL.documentsDirectory.appending(path: "Songs")
    @ObservationIgnored private let takesFolder = URL.documentsDirectory.appending(path: "Recordings")

    init() { refreshTakes() }

    // MARK: Songs

    func importedSongs() -> [Song] {
        midiFiles(in: songsFolder).compactMap { url in
            guard var song = try? MIDIFileParser.load(url: url) else { return nil }
            song.importedURL = url
            return song
        }
    }

    /// Copies a picked file in, so it's still here next time.
    func importSong(from picked: URL) throws -> Song {
        let secured = picked.startAccessingSecurityScopedResource()
        defer { if secured { picked.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: picked)
        let title = picked.deletingPathExtension().lastPathComponent
        var song = try MIDIFileParser.parse(data, title: title)
        guard !PlayalongEngine.playable(song.notes).isEmpty else { throw ImportError.noNotes }
        song.importedURL = try write(data, named: title, in: songsFolder)
        return song
    }

    func remove(_ song: Song) {
        guard let url = song.importedURL else { return }
        attempt { try FileManager.default.removeItem(at: url) }
    }

    // MARK: Recordings

    func saveTake(_ data: Data, title: String) {
        let stamp = Date().formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
            timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        attempt { _ = try write(data, named: "\(title) \(stamp)", in: takesFolder) }
        refreshTakes()
    }

    func delete(_ take: Take) {
        attempt { try FileManager.default.removeItem(at: take.url) }
        refreshTakes()
    }

    func refreshTakes() {
        takes = midiFiles(in: takesFolder).map { url in
            Take(url: url, date: (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast)
        }
        .sorted { $0.date > $1.date }
    }

    // MARK: Files

    enum ImportError: LocalizedError {
        case noNotes
        var errorDescription: String? { "That file has no piano notes in it." }
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func midiFiles(in folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.filter { ["mid", "midi"].contains($0.pathExtension.lowercased()) }
    }

    /// Never overwrites: a second file of the same name gets a number, unless it's the same file.
    private func write(_ data: Data, named name: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var url = folder.appending(path: "\(safe).mid")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            if (try? Data(contentsOf: url)) == data { return url }
            url = folder.appending(path: "\(safe) \(number).mid")
            number += 1
        }
        try data.write(to: url, options: .atomic)
        return url
    }
}

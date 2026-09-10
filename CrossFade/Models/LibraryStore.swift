import Combine
import Foundation

struct AnalyzeResponse: Decodable {
    var tracks: [Track]
}

struct SequenceResponse: Decodable {
    // No explicit CodingKeys: EngineBridge's decoder uses .convertFromSnakeCase,
    // which maps the engine's "ordered_track_ids" to this property automatically.
    var orderedTrackIds: [String]
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published var tracks: [Track] = [] {
        didSet { Persistence.save(tracks, to: Persistence.libraryFile) }
    }
    @Published var isImporting = false
    @Published var importProgress: EngineProgress?
    @Published var lastError: String?

    init() {
        if let saved = Persistence.load([Track].self, from: Persistence.libraryFile) {
            tracks = saved
        }
    }

    /// Lets the user fix bad/missing metadata in place (folder-import titles
    /// are sometimes just messy filenames) without re-running analysis.
    func updateTrackInfo(id: String, title: String, artist: String) {
        guard let idx = tracks.firstIndex(where: { $0.id == id }) else { return }
        tracks[idx].title = title
        tracks[idx].artist = artist
    }

    func importFolder(_ folderPath: String) async {
        isImporting = true
        importProgress = EngineProgress(current: 0, total: 0, label: "starting…")
        defer {
            isImporting = false
            importProgress = nil
        }
        do {
            let response: AnalyzeResponse = try await EngineBridge.run(
                command: ["action": "analyze", "folder": folderPath],
                onProgress: { [weak self] progress in
                    Task { @MainActor in self?.importProgress = progress }
                }
            )
            merge(response.tracks)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func importRekordbox(databasePath: String? = nil) async {
        isImporting = true
        importProgress = EngineProgress(current: 0, total: 0, label: "starting…")
        defer {
            isImporting = false
            importProgress = nil
        }
        do {
            var command: [String: Any] = ["action": "import_rekordbox"]
            if let databasePath { command["database_path"] = databasePath }
            let response: AnalyzeResponse = try await EngineBridge.run(
                command: command,
                onProgress: { [weak self] progress in
                    Task { @MainActor in self?.importProgress = progress }
                }
            )
            merge(response.tracks)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Auto-sequences the given pool of tracks, respecting any pinned entries
    /// (id -> fixed index) the caller supplies from the current setlist.
    func autoSequence(trackIds: [String], pinned: [String: Int] = [:]) async -> [String]? {
        do {
            let response: SequenceResponse = try await EngineBridge.run(command: [
                "action": "sequence",
                "track_ids": trackIds,
                "pinned": pinned
            ])
            return response.orderedTrackIds
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    private func merge(_ newTracks: [Track]) {
        for track in newTracks {
            if let idx = tracks.firstIndex(where: { $0.id == track.id }) {
                tracks[idx] = track
            } else {
                tracks.append(track)
            }
        }
    }
}

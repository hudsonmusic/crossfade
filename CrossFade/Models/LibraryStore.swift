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

struct Suggestion: Decodable, Identifiable {
    var id: String
    var score: Double
}

struct SuggestResponse: Decodable {
    var suggestions: [Suggestion]
}

struct RekordboxPlaylist: Decodable, Identifiable, Hashable {
    var id: String
    var name: String
    var trackCount: Int?
}

struct PlaylistsResponse: Decodable {
    var playlists: [RekordboxPlaylist]
}

@MainActor
final class LibraryStore: ObservableObject {
    // Persisted so the library survives a quit/relaunch - re-analyzing a
    // whole USB drive every time you open the app is a non-starter.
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

    /// Removes a track from the library. Doesn't touch the setlist -
    /// tracks already added to a set stay there even if pulled from the
    /// library later, same as most DJ software.
    func removeTrack(_ id: String) {
        tracks.removeAll { $0.id == id }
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

    /// Analyzes an explicit list of audio files - used for drag-and-drop
    /// import, where the user dropped specific files rather than a folder.
    func importFiles(_ paths: [String]) async {
        guard !paths.isEmpty else { return }
        isImporting = true
        importProgress = EngineProgress(current: 0, total: 0, label: "starting…")
        defer {
            isImporting = false
            importProgress = nil
        }
        do {
            let response: AnalyzeResponse = try await EngineBridge.run(
                command: ["action": "analyze", "files": paths],
                onProgress: { [weak self] progress in
                    Task { @MainActor in self?.importProgress = progress }
                }
            )
            merge(response.tracks)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func importRekordbox(databasePath: String? = nil, playlistId: String? = nil) async {
        isImporting = true
        importProgress = EngineProgress(current: 0, total: 0, label: "starting…")
        defer {
            isImporting = false
            importProgress = nil
        }
        do {
            var command: [String: Any] = ["action": "import_rekordbox"]
            if let databasePath { command["database_path"] = databasePath }
            if let playlistId { command["playlist_id"] = playlistId }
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

    /// Lists the playlists on a connected Rekordbox library, so the
    /// import sheet can offer "just this gig's playlist" instead of
    /// always pulling in the entire USB drive.
    func listRekordboxPlaylists(databasePath: String? = nil) async -> [RekordboxPlaylist] {
        do {
            var command: [String: Any] = ["action": "list_rekordbox_playlists"]
            if let databasePath { command["database_path"] = databasePath }
            let response: PlaylistsResponse = try await EngineBridge.run(command: command)
            return response.playlists
        } catch {
            lastError = error.localizedDescription
            return []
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

    /// Ranks a pool of track ids by how good an opener each would make
    /// (low energy, low percussiveness/density). Pass nil to consider the
    /// whole library.
    func suggestOpeners(trackIds: [String]? = nil, limit: Int = 5) async -> [Suggestion] {
        do {
            var command: [String: Any] = ["action": "suggest_openers", "limit": limit]
            if let trackIds { command["track_ids"] = trackIds }
            let response: SuggestResponse = try await EngineBridge.run(command: command)
            return response.suggestions
        } catch {
            lastError = error.localizedDescription
            return []
        }
    }

    /// Ranks a pool of candidate ids by how well each would follow
    /// `currentTrackId` (the last track in the setlist). Pass nil to get
    /// opener suggestions instead - useful when the setlist is empty.
    func suggestNext(after currentTrackId: String?, candidates: [String], limit: Int = 5) async -> [Suggestion] {
        guard !candidates.isEmpty else { return [] }
        do {
            var command: [String: Any] = ["action": "suggest_next", "track_ids": candidates, "limit": limit]
            if let currentTrackId { command["current_track_id"] = currentTrackId }
            let response: SuggestResponse = try await EngineBridge.run(command: command)
            return response.suggestions
        } catch {
            lastError = error.localizedDescription
            return []
        }
    }

    private func merge(_ newTracks: [Track]) {
        // Built up locally and assigned once - assigning `tracks`
        // per-track here would fire the didSet (disk save) and any
        // SwiftUI .task(id: tracks.count) observers once per track,
        // which is exactly the kind of per-item overhead that made
        // Rekordbox imports painfully slow before.
        var updated = tracks
        for track in newTracks {
            if let idx = updated.firstIndex(where: { $0.id == track.id }) {
                updated[idx] = track
            } else {
                updated.append(track)
            }
        }
        tracks = updated
    }
}

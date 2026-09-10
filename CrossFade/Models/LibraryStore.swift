import Combine
import Foundation

struct AnalyzeResponse: Decodable {
    var tracks: [Track]
}

struct SequenceResponse: Decodable {
    var orderedTrackIds: [String]

    enum CodingKeys: String, CodingKey {
        case orderedTrackIds = "ordered_track_ids"
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published var tracks: [Track] = []
    @Published var isImporting = false
    @Published var lastError: String?

    func importFolder(_ folderPath: String) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let response: AnalyzeResponse = try await EngineBridge.run(command: [
                "action": "analyze",
                "folder": folderPath
            ])
            merge(response.tracks)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func importRekordbox(databasePath: String? = nil) async {
        isImporting = true
        defer { isImporting = false }
        do {
            var command: [String: Any] = ["action": "import_rekordbox"]
            if let databasePath { command["database_path"] = databasePath }
            let response: AnalyzeResponse = try await EngineBridge.run(command: command)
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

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

/// Which Rekordbox library the playlists were read from: a USB export,
/// or (when no USB is found) the Rekordbox app's library on this Mac.
struct RekordboxSource: Decodable, Hashable {
    var kind: String // "usb" | "desktop"
    var name: String
    /// Set when no USB was found, explaining why / what to do.
    var hint: String?
}

struct PlaylistsResponse: Decodable {
    var playlists: [RekordboxPlaylist]
    var source: RekordboxSource?
}

/// Final stdout result of the engine's `analyze_vibe` action. Per-track
/// results arrive earlier, streamed on stderr (see VibeInbox).
struct VibeAnalysisSummary: Decodable {
    var analyzed: Int
    var failed: Int
}

/// Collects the engine's streamed `VIBE {...}` / `VIBE_FAILED {...}`
/// lines (delivered on a background thread) until the main actor drains
/// them. Lock-protected because the two sides run on different threads.
final class VibeInbox: @unchecked Sendable {
    private struct Hit: Decodable { var id: String; var vibe: VibeProfile }
    private struct Miss: Decodable { var id: String }

    private let lock = NSLock()
    private var vibes: [String: VibeProfile] = [:]
    private var failed: Set<String> = []

    /// Parses one stderr line; returns how many results are waiting.
    func receive(_ line: String) -> Int {
        // Plain JSONDecoder on purpose: no key conversion, ids stay verbatim.
        let decoder = JSONDecoder()
        lock.lock(); defer { lock.unlock() }
        if line.hasPrefix("VIBE "), let data = line.dropFirst(5).data(using: .utf8),
           let hit = try? decoder.decode(Hit.self, from: data) {
            vibes[hit.id] = hit.vibe
        } else if line.hasPrefix("VIBE_FAILED "), let data = line.dropFirst(12).data(using: .utf8),
                  let miss = try? decoder.decode(Miss.self, from: data) {
            failed.insert(miss.id)
        }
        return vibes.count + failed.count
    }

    func drain() -> (vibes: [String: VibeProfile], failed: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        defer { vibes = [:]; failed = [] }
        return (vibes, failed)
    }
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

    // Vibe analysis for tracks that arrive without it (Rekordbox imports
    // bring BPM/key but no vibe). Runs in the background in batches.
    @Published private(set) var isAnalyzing = false
    @Published private(set) var analysisProgress: EngineProgress?
    /// Ids whose files couldn't be analyzed this session (missing or
    /// undecodable) - skipped on later runs so they aren't retried forever.
    private var failedAnalysisIds: Set<String> = []
    private var analysisTask: Task<Void, Never>?

    /// Tracks that still need vibe analysis and have a file to analyze.
    var tracksNeedingAnalysis: [Track] {
        tracks.filter { $0.vibe == nil && !$0.filePath.isEmpty && !failedAnalysisIds.contains($0.id) }
    }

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

    /// Removes every track from the library in one go (one save, not one
    /// per track). Like removeTrack, saved setlists are left untouched.
    func clearLibrary() {
        cancelVibeAnalysis()
        failedAnalysisIds = []
        tracks = []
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
            // Rekordbox supplies BPM/key but not vibe - fill it in now,
            // in the background, so the tracks are fully usable.
            startVibeAnalysis()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Analyzes vibe for every track that's missing it, in the background.
    /// One engine run for the whole set: results stream back per track
    /// and are applied in small chunks, so progress is saved as it goes
    /// (quitting or stopping loses nothing already analyzed). No-op if
    /// already running.
    func startVibeAnalysis() {
        guard !isAnalyzing else { return }
        let pending = tracksNeedingAnalysis
        guard !pending.isEmpty else { return }

        isAnalyzing = true
        analysisProgress = EngineProgress(current: 0, total: pending.count, label: "starting…")
        let inbox = VibeInbox()
        analysisTask = Task { [weak self] in
            do {
                let _: VibeAnalysisSummary = try await EngineBridge.run(
                    command: [
                        "action": "analyze_vibe",
                        "tracks": pending.map { ["id": $0.id, "filePath": $0.filePath] },
                    ],
                    onProgress: { progress in
                        Task { @MainActor in self?.analysisProgress = progress }
                    },
                    onLine: { line in
                        // Apply in chunks: every track would mean a disk
                        // save + SwiftUI update per result.
                        if inbox.receive(line) >= 25 {
                            Task { @MainActor in self?.drain(inbox) }
                        }
                    }
                )
            } catch is CancellationError {
                // Stopped by the user - everything received so far is kept.
            } catch {
                self?.lastError = "Vibe analysis stopped: \(error.localizedDescription)"
            }
            // The engine has exited and every stderr line has been read by
            // now, so this final drain picks up whatever is left.
            self?.drain(inbox)
            self?.isAnalyzing = false
            self?.analysisProgress = nil
            self?.analysisTask = nil
        }
    }

    /// Stops analysis immediately (terminates the engine); tracks already
    /// analyzed are kept.
    func cancelVibeAnalysis() {
        analysisTask?.cancel()
    }

    private func drain(_ inbox: VibeInbox) {
        let (vibes, failedIds) = inbox.drain()
        failedAnalysisIds.formUnion(failedIds)
        guard !vibes.isEmpty else { return }
        // One assignment per chunk (one disk save), not one per track.
        var updated = tracks
        for idx in updated.indices {
            if let vibe = vibes[updated[idx].id] { updated[idx].vibe = vibe }
        }
        tracks = updated
    }

    /// Lists the playlists on a connected Rekordbox library, so the
    /// import sheet can offer "just this gig's playlist" instead of
    /// always pulling in the entire USB drive.
    func listRekordboxPlaylists(databasePath: String? = nil) async -> PlaylistsResponse? {
        do {
            var command: [String: Any] = ["action": "list_rekordbox_playlists"]
            if let databasePath { command["database_path"] = databasePath }
            return try await EngineBridge.run(command: command)
        } catch {
            lastError = error.localizedDescription
            return nil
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
        for var track in newTracks {
            if let idx = updated.firstIndex(where: { $0.id == track.id }) {
                // Re-importing from Rekordbox brings no vibe; keep the one
                // already analyzed rather than wiping it.
                if track.vibe == nil { track.vibe = updated[idx].vibe }
                updated[idx] = track
            } else {
                updated.append(track)
            }
        }
        tracks = updated
    }
}

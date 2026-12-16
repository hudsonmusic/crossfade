import AppKit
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

/// Collects streamed `MB {"id", "info"}` lines from the engine's
/// musicbrainz action until the main actor applies them.
final class MusicBrainzInbox: @unchecked Sendable {
    private struct Line: Decodable { var id: String; var info: MusicBrainzInfo }
    private let lock = NSLock()
    private var infos: [String: MusicBrainzInfo] = [:]

    func receive(_ line: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        if line.hasPrefix("MB "), let data = line.dropFirst(3).data(using: .utf8),
           let parsed = try? JSONDecoder().decode(Line.self, from: data) {
            infos[parsed.id] = parsed.info
        }
        return infos.count
    }

    func drain() -> [String: MusicBrainzInfo] {
        lock.lock(); defer { lock.unlock() }
        defer { infos = [:] }
        return infos
    }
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
    private var embedded: Set<String> = []
    /// Every id that got a sound fingerprint this run (never drained).
    private(set) var allEmbedded: Set<String> = []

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
        } else if line.hasPrefix("EMBEDDED "), let data = line.dropFirst(9).data(using: .utf8),
                  let hit = try? decoder.decode(Miss.self, from: data) {
            embedded.insert(hit.id)
            allEmbedded.insert(hit.id)
        }
        return vibes.count + failed.count + embedded.count
    }

    func drain() -> (vibes: [String: VibeProfile], failed: Set<String>, embedded: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        defer { vibes = [:]; failed = []; embedded = [] }
        return (vibes, failed, embedded)
    }

    func embeddedSoFar() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        return allEmbedded
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    // Persisted so the library survives a quit/relaunch - re-analyzing a
    // whole USB drive every time you open the app is a non-starter.
    @Published var tracks: [Track] = [] {
        didSet {
            Persistence.save(tracks, to: Persistence.libraryFile)
            statusCache = nil
        }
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
    private var failedAnalysisIds: Set<String> = [] { didSet { statusCache = nil } }
    /// Tracks the engine couldn't fingerprint this session (e.g. the
    /// Essentia model isn't available) - not retried until relaunch.
    private var noSoundProfileIds: Set<String> = [] { didSet { statusCache = nil } }
    /// analysisStatus checks every file on disk - computed once per
    /// library change (or drive plugged in / ejected), not on every redraw.
    private var statusCache: AnalysisStatus?
    private var volumeObservers: [NSObjectProtocol] = []
    @Published private(set) var isLookingUpMusicBrainz = false
    @Published private(set) var musicBrainzProgress: EngineProgress?
    private var musicBrainzTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?

    /// The library's current copy of a track. Setlists store their own
    /// copies, which go stale when a re-import adds data (phrases, vibe);
    /// views use this so they always show the freshest analysis.
    func latest(_ track: Track) -> Track {
        tracks.first { $0.id == track.id } ?? track
    }

    /// Where the library's unfinished analysis stands.
    struct AnalysisStatus {
        /// Vibe and/or a sound fingerprint ("Sounds Like") still missing,
        /// and the file is there to analyze.
        var needed: [Track] = []
        /// Unfinished, but the file isn't reachable (e.g. its USB isn't
        /// plugged in) - analyzed once it's back.
        var offline: [Track] = []
        /// The engine tried and couldn't (undecodable file); retried only
        /// if the file changes.
        var unavailable: [Track] = []
    }

    var analysisStatus: AnalysisStatus {
        if let statusCache { return statusCache }
        let status = computeAnalysisStatus()
        statusCache = status
        return status
    }

    private func computeAnalysisStatus() -> AnalysisStatus {
        var status = AnalysisStatus()
        for track in tracks where !track.filePath.isEmpty {
            let needsVibe = track.vibe == nil && !failedAnalysisIds.contains(track.id)
            let needsProfile = Self.wantsSoundProfiles && track.hasSoundProfile != true
                && !noSoundProfileIds.contains(track.id)
            guard needsVibe || needsProfile else { continue }
            guard let signature = Self.fileSignature(track.filePath) else {
                status.offline.append(track)
                continue
            }
            if track.analysisUnavailable == signature {
                status.unavailable.append(track)
            } else {
                status.needed.append(track)
            }
        }
        return status
    }

    /// Tracks that still need analysis and have a file to analyze.
    var tracksNeedingAnalysis: [Track] { analysisStatus.needed }

    /// Size + modification date, or nil if the file isn't reachable.
    nonisolated static func fileSignature(_ path: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size)-\(Int(modified))"
    }

    /// Remembers that these files couldn't be analyzed (survives relaunch).
    private func markUnavailable(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var updated = tracks
        var changed = false
        for idx in updated.indices where ids.contains(updated[idx].id) {
            guard let signature = Self.fileSignature(updated[idx].filePath) else { continue }
            updated[idx].analysisUnavailable = signature
            changed = true
        }
        if changed { tracks = updated }
    }

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.statusCache = nil
                    self?.objectWillChange.send()
                }
            })
        }
        let file = Persistence.libraryFile
        if let saved = Persistence.load([Track].self, from: file) {
            tracks = saved
            if !saved.isEmpty { Persistence.backUp(file, to: Persistence.libraryBackupFile) }
        } else if FileManager.default.fileExists(atPath: file.path) {
            // Unreadable: keep it aside before anything saves over it.
            let stamp = Int(Date().timeIntervalSince1970)
            Persistence.backUp(file, to: file.deletingLastPathComponent()
                .appendingPathComponent("library.unreadable-\(stamp).json"))
        }
    }

    /// Shows an engine error to the user - except cancellation, which is
    /// routine: SwiftUI cancels a view's `.task` whenever its id changes
    /// (e.g. suggestions reload as tracks are added), and the engine run
    /// for the stale request is stopped on purpose. Not an error.
    private func report(_ error: Error) {
        if error is CancellationError || Task.isCancelled { return }
        lastError = error.localizedDescription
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
    private static var cleanNames: Bool { Prefs.bool(Prefs.cleanNames, default: true) }

    private static var wantsSoundProfiles: Bool { Prefs.bool(Prefs.buildSoundProfiles, default: true) }

    /// Engine worker count from Preferences → Analysis → CPU use (0 = engine default).
    private static var analysisWorkers: Int {
        (AnalysisCPU(rawValue: Prefs.string(Prefs.analysisCPU) ?? "") ?? .balanced).workers ?? 0
    }

    /// Deletes all saved analysis (index, sound profiles, waveforms). The
    /// library keeps the vibe values it shows; sound profiles are rebuilt
    /// on the next Analyze.
    func clearSavedAnalysis() {
        cancelVibeAnalysis()
        AnalysisStorage.clear()
        noSoundProfileIds = []
        var updated = tracks
        for idx in updated.indices {
            updated[idx].hasSoundProfile = nil
            updated[idx].analysisUnavailable = nil
        }
        tracks = updated
    }

    func clearLibrary() {
        Persistence.backUp(Persistence.libraryFile, to: Persistence.libraryBackupFile)
        cancelVibeAnalysis()
        cancelMusicBrainzLookup()
        failedAnalysisIds = []
        noSoundProfileIds = []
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
                command: ["action": "analyze", "folder": folderPath, "clean_names": Self.cleanNames],
                onProgress: { [weak self] progress in
                    Task { @MainActor [weak self] in self?.importProgress = progress }
                }
            )
            merge(response.tracks)
        } catch {
            report(error)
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
                command: ["action": "analyze", "files": paths, "clean_names": Self.cleanNames],
                onProgress: { [weak self] progress in
                    Task { @MainActor [weak self] in self?.importProgress = progress }
                }
            )
            merge(response.tracks)
        } catch {
            report(error)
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
            var command: [String: Any] = ["action": "import_rekordbox", "clean_names": Self.cleanNames]
            if let databasePath { command["database_path"] = databasePath }
            if let playlistId { command["playlist_id"] = playlistId }
            let response: AnalyzeResponse = try await EngineBridge.run(
                command: command,
                onProgress: { [weak self] progress in
                    Task { @MainActor [weak self] in self?.importProgress = progress }
                }
            )
            merge(response.tracks)
            // Rekordbox supplies BPM/key but not vibe - fill it in now,
            // in the background (only songs never analyzed before: the
            // rest came back with their saved analysis).
            if Prefs.bool(Prefs.autoAnalyze, default: true) { startVibeAnalysis() }
            if Prefs.bool(Prefs.autoMusicBrainz, default: false) {
                let ids = Set(response.tracks.map(\.id))
                startMusicBrainzLookup(tracks.filter { ids.contains($0.id) })
            }
        } catch {
            report(error)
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
                        "workers": Self.analysisWorkers,
                        "tracks": pending.map { track -> [String: Any] in
                            [
                                "id": track.id,
                                "filePath": track.filePath,
                                "needsVibe": track.vibe == nil,
                                "needsEmbedding": Self.wantsSoundProfiles && track.hasSoundProfile != true,
                            ]
                        },
                    ],
                    onProgress: { progress in
                        Task { @MainActor [weak self] in self?.analysisProgress = progress }
                    },
                    onLine: { line in
                        // Apply in chunks: every track would mean a disk
                        // save + SwiftUI update per result.
                        if inbox.receive(line) >= 25 {
                            Task { @MainActor [weak self] in self?.drain(inbox) }
                        }
                    }
                )
                // Finished: tracks that needed a fingerprint but didn't get
                // one can't be fingerprinted (model unavailable / decode
                // error) - stop listing them as needing analysis.
                let embedded = inbox.embeddedSoFar()
                let missing = pending
                    .filter { Self.wantsSoundProfiles && $0.hasSoundProfile != true && !embedded.contains($0.id) }
                    .map(\.id)
                self?.noSoundProfileIds.formUnion(missing)
                self?.markUnavailable(Set(missing))
            } catch is CancellationError {
                // Stopped by the user - everything received so far is kept.
            } catch {
                self?.lastError = "Analysis stopped: \(error.localizedDescription)"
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
        let (vibes, failedIds, embedded) = inbox.drain()
        failedAnalysisIds.formUnion(failedIds)
        markUnavailable(failedIds)
        guard !vibes.isEmpty || !embedded.isEmpty else { return }
        // One assignment per chunk (one disk save), not one per track.
        var updated = tracks
        for idx in updated.indices {
            let id = updated[idx].id
            if let vibe = vibes[id] { updated[idx].vibe = vibe }
            if embedded.contains(id) { updated[idx].hasSoundProfile = true }
        }
        tracks = updated
    }

    // MARK: - Sounds Like

    /// Library tracks that sound most like `track` (Discogs-EffNet sound
    /// fingerprints, nudged by MusicBrainz label/genre matches). Returns
    /// nil if this track has no fingerprint yet.
    func similarTracks(to track: Track, limit: Int = 8) async -> [SimilarTrack]? {
        struct Result: Decodable { var id: String; var score: Double; var reasons: [String] }
        struct Response: Decodable { var available: Bool; var results: [Result] }
        do {
            let response: Response = try await EngineBridge.run(command: [
                "action": "similar", "track_id": track.id, "file_path": track.filePath, "limit": limit,
                "candidates": tracks
                    .filter { $0.hasSoundProfile == true && $0.id != track.id }
                    .map { ["id": $0.id, "filePath": $0.filePath] },
            ])
            guard response.available else { return nil }
            let byId = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return response.results.compactMap { r in
                byId[r.id].map { SimilarTrack(track: $0, score: r.score, reasons: r.reasons) }
            }
        } catch {
            return nil
        }
    }

    // MARK: - MusicBrainz

    /// Looks up release info (label, year, genres) on MusicBrainz for the
    /// given tracks - or every track not looked up yet - in the
    /// background. Slow by design (MusicBrainz allows ~1 request/second),
    /// results are saved as they arrive, and each track is only ever
    /// looked up once. Only artist + title are sent.
    func startMusicBrainzLookup(_ only: [Track]? = nil) {
        guard !isLookingUpMusicBrainz else { return }
        let pending = (only ?? tracks).filter { $0.musicBrainz == nil }
        guard !pending.isEmpty else { return }
        isLookingUpMusicBrainz = true
        musicBrainzProgress = EngineProgress(current: 0, total: pending.count, label: "starting…")
        let inbox = MusicBrainzInbox()
        musicBrainzTask = Task { [weak self] in
            struct Summary: Decodable { var matched: Int; var checked: Int }
            do {
                let _: Summary = try await EngineBridge.run(
                    command: [
                        "action": "musicbrainz",
                        "tracks": pending.map { ["id": $0.id, "title": $0.title, "artist": $0.artist] },
                    ],
                    onProgress: { progress in
                        Task { @MainActor [weak self] in self?.musicBrainzProgress = progress }
                    },
                    onLine: { line in
                        if inbox.receive(line) >= 10 {
                            Task { @MainActor [weak self] in self?.applyMusicBrainz(inbox) }
                        }
                    }
                )
            } catch is CancellationError {
            } catch {
                self?.lastError = "MusicBrainz lookup stopped: \(error.localizedDescription)"
            }
            self?.applyMusicBrainz(inbox)
            self?.isLookingUpMusicBrainz = false
            self?.musicBrainzProgress = nil
            self?.musicBrainzTask = nil
        }
    }

    func cancelMusicBrainzLookup() {
        musicBrainzTask?.cancel()
    }

    private func applyMusicBrainz(_ inbox: MusicBrainzInbox) {
        let infos = inbox.drain()
        guard !infos.isEmpty else { return }
        var updated = tracks
        for idx in updated.indices {
            if let info = infos[updated[idx].id] { updated[idx].musicBrainz = info }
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
            report(error)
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
                "tracks": enginePool(trackIds),
                "pinned": pinned
            ])
            return response.orderedTrackIds
        } catch {
            report(error)
            return nil
        }
    }

    /// Ranks a pool of track ids by how good an opener each would make
    /// (low energy, low percussiveness/density). Pass nil to consider the
    /// whole library.
    func suggestOpeners(trackIds: [String]? = nil, limit: Int = 5,
                        shuffle: Bool = false, excluding: [String] = []) async -> [Suggestion] {
        do {
            let command: [String: Any] = [
                "action": "suggest_openers", "limit": limit,
                "tracks": enginePool(trackIds),
                "shuffle": shuffle, "exclude_ids": excluding,
            ]
            let response: SuggestResponse = try await EngineBridge.run(command: command)
            return response.suggestions
        } catch {
            report(error)
            return []
        }
    }

    /// Ranks a pool of candidate ids by how well each would follow
    /// `currentTrackId` (the last track in the setlist). Pass nil to get
    /// opener suggestions instead - useful when the setlist is empty.
    func suggestNext(after currentTrackId: String?, candidates: [String], limit: Int = 5,
                     shuffle: Bool = false, excluding: [String] = [],
                     setIds: [String] = []) async -> [Suggestion] {
        guard !candidates.isEmpty else { return [] }
        do {
            var command: [String: Any] = [
                "action": "suggest_next", "track_ids": candidates, "limit": limit,
                "shuffle": shuffle, "exclude_ids": excluding,
                "tracks": enginePool(candidates + setIds + [currentTrackId].compactMap { $0 }),
                // The set's last few, for its energy trend and artist spacing.
                "context_ids": Array(setIds.suffix(4)), "set_ids": setIds,
            ]
            if let currentTrackId { command["current_track_id"] = currentTrackId }
            let response: SuggestResponse = try await EngineBridge.run(command: command)
            return response.suggestions
        } catch {
            report(error)
            return []
        }
    }

    /// Bridge routes from one track to another through `candidates`
    /// (steps 0 = let the engine pick how many). nil if the engine failed.
    func bridge(from: Track, to: Track, steps: Int, candidates: [String],
                setIds: [String]) async -> (steps: Int, routes: [[String]])? {
        struct Route: Decodable { var ids: [String] }
        struct Response: Decodable { var steps: Int; var routes: [Route] }
        do {
            let response: Response = try await EngineBridge.run(command: [
                "action": "bridge", "from_id": from.id, "to_id": to.id, "steps": steps,
                "track_ids": candidates, "set_ids": setIds, "count": 3,
                "tracks": enginePool(candidates + setIds + [from.id, to.id]),
            ])
            return (response.steps, response.routes.map(\.ids))
        } catch {
            report(error)
            return nil
        }
    }

    /// What the engine needs per track to judge it - tempo, key, vibe,
    /// plus name/artist (other versions, artist spacing), length and
    /// intro (mixability), file (sound fingerprint) and favorite -
    /// straight from the library, so every song counts.
    private func enginePool(_ ids: [String]?) -> [[String: Any]] {
        let pool: [Track]
        if let ids {
            let wanted = Set(ids)
            pool = tracks.filter { wanted.contains($0.id) }
        } else {
            pool = tracks
        }
        // Each id once (callers may pass overlapping lists).
        var seen = Set<String>()
        return pool.filter { seen.insert($0.id).inserted }.map { track in
            var item: [String: Any] = ["id": track.id]
            if let bpm = track.bpm { item["bpm"] = bpm }
            if let key = track.key { item["key"] = ["number": key.number, "is_major": key.isMajor] }
            if let vibe = track.vibe {
                item["vibe"] = ["energy": vibe.energy, "percussiveness": vibe.percussiveness,
                                "density": vibe.density, "brightness": vibe.brightness]
            }
            item["title"] = track.title
            item["artist"] = track.artist
            if !track.filePath.isEmpty { item["filePath"] = track.filePath }
            if let duration = track.durationSeconds { item["durationSeconds"] = duration }
            if let mood = track.phraseMood { item["phraseMood"] = mood }
            if let phrases = track.phrases, !phrases.isEmpty {
                item["introBeats"] = phrases.prefix { $0.kind == "intro" }.reduce(0) { $0 + $1.beats }
            }
            if TagStore.shared?.isFavorite(track.id) == true { item["favorite"] = true }
            return item
        }
    }

    private func merge(_ newTracks: [Track]) {
        // Built up locally and assigned once - assigning `tracks`
        // per-track here would fire the didSet (disk save) and any
        // SwiftUI .task(id: tracks.count) observers once per track,
        // which is exactly the kind of per-item overhead that made
        // Rekordbox imports painfully slow before.
        var updated = tracks
        // id -> position, so a 3,000-song re-import is one pass, not
        // 3,000 linear searches.
        var position = Dictionary(updated.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Date()
        for var track in newTracks {
            if let idx = position[track.id] {
                // Re-importing from Rekordbox brings no vibe; keep the one
                // already analyzed rather than wiping it.
                if track.vibe == nil { track.vibe = updated[idx].vibe }
                if track.hasSoundProfile == nil { track.hasSoundProfile = updated[idx].hasSoundProfile }
                if track.musicBrainz == nil { track.musicBrainz = updated[idx].musicBrainz }
                track.addedAt = updated[idx].addedAt ?? track.addedAt
                updated[idx] = track
            } else {
                if track.addedAt == nil { track.addedAt = now }
                position[track.id] = updated.count
                updated.append(track)
            }
        }
        tracks = updated
    }
}

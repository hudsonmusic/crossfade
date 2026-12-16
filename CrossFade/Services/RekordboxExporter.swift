import AppKit
import Foundation

/// Summary of a Rekordbox XML export (see PythonEngine/engine/rekordbox_export.py).
struct RekordboxExportResult: Decodable {
    var outputPath: String
    var playlistCount: Int
    var trackCount: Int
    /// Linked to a track already in the Rekordbox collection (keeps its cues/grid).
    var matchedCount: Int
    /// Not found in the collection - Rekordbox adds these as new tracks.
    var newTrackTitles: [String]
    /// No playable file anywhere (e.g. the USB they came from is unplugged).
    var missingTitles: [String]
}

/// Writes every saved setlist into one Rekordbox XML file, as playlists
/// under a "Crossfade" folder. The file lives at a fixed path so you only
/// have to point Rekordbox at it once; each export refreshes it.
enum RekordboxExporter {
    static var outputURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Music/Crossfade/Crossfade Setlists.xml")
    }

    /// Where single-set playlist files go (one per set name).
    static var setsFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Crossfade/Sets")
    }

    /// The open set as "<name>.m3u8" - Rekordbox imports it as a new
    /// playlist in one step (File > Import > Import Playlist, or drag it
    /// onto Playlists), linked to the songs it already has.
    static func exportPlaylist(name: String, tracks: [Track]) async throws -> RekordboxExportResult {
        let safeName = name
            .components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let url = setsFolder.appendingPathComponent((safeName.isEmpty ? "Crossfade Set" : safeName) + ".m3u8")
        return try await EngineBridge.run(command: [
            "action": "export_rekordbox_playlist",
            "name": name,
            "output_path": url.path,
            "tracks": tracks.map { t -> [String: Any] in
                var dict: [String: Any] = ["title": t.title, "artist": t.artist, "filePath": t.filePath]
                if let duration = t.durationSeconds { dict["durationSeconds"] = duration }
                return dict
            },
        ])
    }

    /// Opens Rekordbox if it's installed (it's where the next step happens).
    static func openRekordbox() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.pioneerdj.rekordboxdj") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func export(_ setlists: [SavedSetlist]) async throws -> RekordboxExportResult {
        let payload: [[String: Any]] = setlists
            .filter { !$0.entries.isEmpty }
            .map { saved in
                [
                    "name": saved.name,
                    "tracks": saved.entries.map { entry -> [String: Any] in
                        let t = entry.track
                        var dict: [String: Any] = [
                            "title": t.title,
                            "artist": t.artist,
                            "filePath": t.filePath,
                        ]
                        if let bpm = t.bpm { dict["bpm"] = bpm }
                        if let duration = t.durationSeconds { dict["durationSeconds"] = duration }
                        return dict
                    },
                ]
            }
        return try await EngineBridge.run(command: [
            "action": "export_rekordbox_xml",
            "output_path": outputURL.path,
            "setlists": payload,
        ])
    }
}

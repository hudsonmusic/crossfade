import Foundation

/// Turns a setlist into an M3U playlist file, the one format basically
/// every DJ/media app (including Rekordbox) can import. Without this,
/// a finished setlist was stuck inside Crossfade with no way out.
enum SetlistExporter {
    static func m3u(for entries: [SetlistEntry]) -> String {
        var lines = ["#EXTM3U"]
        for entry in entries {
            let track = entry.track
            let seconds = Int(track.durationSeconds ?? 0)
            lines.append("#EXTINF:\(seconds),\(track.artist) - \(track.title)")
            // Fall back to the title if there's no real file path (e.g. a
            // Rekordbox-imported track whose path didn't resolve) so the
            // playlist is still readable, even if that line won't play.
            lines.append(track.filePath.isEmpty ? track.title : track.filePath)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

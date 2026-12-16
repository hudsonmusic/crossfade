import Foundation

/// Saves/loads the library and setlist to disk so they survive an app
/// relaunch. Previously everything lived only in @Published in-memory
/// state - quitting the app silently threw away your whole setlist and
/// meant re-analyzing your entire library every session.
enum Persistence {
    private static var directory: URL {
        #if DEBUG
        // Test builds can run on a copy of the data, never the real files.
        if let override = ProcessInfo.processInfo.environment["CROSSFADE_DATA_DIR"], !override.isEmpty {
            let dir = URL(fileURLWithPath: override, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        #endif
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Crossfade", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var libraryFile: URL { directory.appendingPathComponent("library.json") }
    /// Legacy single-setlist file - only read once, during migration to
    /// `setlistsFile` (see SetlistStore.init). Never written to anymore.
    static var setlistFile: URL { directory.appendingPathComponent("setlist.json") }
    static var setlistsFile: URL { directory.appendingPathComponent("setlists.json") }

    static func save<T: Encodable>(_ value: T, to url: URL) {
        do {
            let data = try JSONEncoder().encode(value)
            try data.write(to: url, options: .atomic)
        } catch {
            print("Persistence save failed for \(url.lastPathComponent): \(error)")
        }
    }

    /// Copy of the library from the last launch (and from just before a
    /// Clear Library), so an emptied library can always be restored.
    static var libraryBackupFile: URL { directory.appendingPathComponent("library.backup.json") }

    /// Copies `url` to `backup`, replacing an older backup.
    static func backUp(_ url: URL, to backup: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.copyItem(at: url, to: backup)
    }

    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

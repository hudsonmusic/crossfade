import Combine
import Foundation

/// Your favorites and your own tags ("dubby", "vocal", "tool"...), kept in
/// their own file (tags.json) by track id - separate from library.json so
/// re-importing a USB, re-analyzing or clearing the library never wipes
/// them, and they come back when the same tracks are imported again.
@MainActor
final class TagStore: ObservableObject {
    struct Stored: Codable {
        var favorites: [String] = []
        var tags: [String: [String]] = [:]
    }

    @Published private(set) var favorites: Set<String> = []
    /// Track id -> its tags, in the order they were added.
    @Published private(set) var tags: [String: [String]] = [:]

    static var file: URL {
        Persistence.libraryFile.deletingLastPathComponent().appendingPathComponent("tags.json")
    }

    static weak var shared: TagStore?

    init() {
        if let stored = Persistence.load(Stored.self, from: Self.file) {
            favorites = Set(stored.favorites)
            tags = stored.tags
        }
        Self.shared = self
    }

    // MARK: - Favorites

    func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    func toggleFavorite(_ id: String) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
        save()
    }

    // MARK: - Tags

    func tags(for id: String) -> [String] { tags[id] ?? [] }

    func has(_ tag: String, _ id: String) -> Bool {
        tags[id]?.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } ?? false
    }

    /// Every tag in use, most-used first - for the filter bar and picker.
    var allTags: [String] {
        var counts: [String: Int] = [:]
        var display: [String: String] = [:]
        for list in tags.values {
            for tag in list {
                let key = tag.lowercased()
                counts[key, default: 0] += 1
                if display[key] == nil { display[key] = tag }
            }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .compactMap { display[$0.key] }
    }

    func add(_ tag: String, to id: String) {
        let clean = Self.clean(tag)
        guard !clean.isEmpty, !has(clean, id) else { return }
        // Reuse the existing spelling of a tag ("Dubby" not "dubby").
        let spelled = allTags.first { $0.caseInsensitiveCompare(clean) == .orderedSame } ?? clean
        tags[id, default: []].append(spelled)
        save()
    }

    func remove(_ tag: String, from id: String) {
        tags[id]?.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
        if tags[id]?.isEmpty == true { tags[id] = nil }
        save()
    }

    func toggle(_ tag: String, on id: String) {
        has(tag, id) ? remove(tag, from: id) : add(tag, to: id)
    }

    /// Renames a tag on every track.
    func rename(_ tag: String, to newName: String) {
        let clean = Self.clean(newName)
        guard !clean.isEmpty else { return }
        for (id, list) in tags {
            var seen = Set<String>()
            tags[id] = list.map { $0.caseInsensitiveCompare(tag) == .orderedSame ? clean : $0 }
                .filter { seen.insert($0.lowercased()).inserted }
        }
        save()
    }

    /// Removes a tag from every track.
    func deleteTag(_ tag: String) {
        for id in tags.keys { remove(tag, from: id) }
        save()
    }

    static func clean(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "#,")))
    }

    private func save() {
        Persistence.save(Stored(favorites: favorites.sorted(), tags: tags), to: Self.file)
    }
}

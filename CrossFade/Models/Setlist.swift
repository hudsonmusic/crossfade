import Combine
import Foundation
import SwiftUI

/// A scored transition between two consecutive tracks in a setlist.
struct TransitionScore: Codable, Hashable {
    var bpmDelta: Double
    var keyDistance: Double
    var vibeDistance: Double

    /// Weighted composite score, lower = smoother transition.
    /// Weights are a starting point — tune once you have real sets to judge against.
    var composite: Double {
        (bpmDelta / 4.0) * 0.35 + keyDistance * 0.4 + vibeDistance * 0.25
    }

    var qualityLabel: String {
        switch composite {
        case ..<1.0: return "Smooth"
        case ..<2.0: return "OK"
        default: return "Rough"
        }
    }
}

extension Track {
    /// Computes a transition score to the next track, purely from already-known
    /// analysis data — no need to call back into the Python engine for this.
    func transition(to next: Track) -> TransitionScore? {
        guard let bpm1 = bpm, let bpm2 = next.bpm,
              let key1 = key, let key2 = next.key,
              let vibe1 = vibe, let vibe2 = next.vibe else { return nil }
        return TransitionScore(
            bpmDelta: abs(bpm1 - bpm2),
            keyDistance: key1.distance(to: key2),
            vibeDistance: vibe1.distance(to: vibe2)
        )
    }
}

struct SetlistEntry: Codable, Identifiable, Hashable {
    var id: String { track.id }
    var track: Track
    var pinned: Bool = false
}

/// A single saved/named setlist. Professional use means more than one
/// working set (different gigs, back-to-back options to compare) rather
/// than a single setlist that gets overwritten every time.
struct SavedSetlist: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var entries: [SetlistEntry] = []
    var createdAt: Date = Date()
}

@MainActor
final class SetlistStore: ObservableObject {
    @Published var setlists: [SavedSetlist] = [] {
        didSet { Persistence.save(setlists, to: Persistence.setlistsFile) }
    }
    @Published var activeId: String? {
        didSet {
            if let activeId {
                UserDefaults.standard.set(activeId, forKey: "activeSetlistId")
            }
        }
    }

    private static let activeIdDefaultsKey = "activeSetlistId"

    init() {
        if let saved = Persistence.load([SavedSetlist].self, from: Persistence.setlistsFile), !saved.isEmpty {
            setlists = saved
        } else if let legacyEntries = Persistence.load([SetlistEntry].self, from: Persistence.setlistFile) {
            // One-time migration from the old single-setlist file.
            setlists = [SavedSetlist(name: "My Set", entries: legacyEntries)]
        } else {
            setlists = [SavedSetlist(name: "My Set")]
        }

        let storedActiveId = UserDefaults.standard.string(forKey: Self.activeIdDefaultsKey)
        activeId = setlists.first(where: { $0.id == storedActiveId })?.id ?? setlists.first?.id
    }

    private var activeIndex: Int? {
        guard let activeId else { return nil }
        return setlists.firstIndex { $0.id == activeId }
    }

    var activeSetlist: SavedSetlist? {
        activeIndex.map { setlists[$0] }
    }

    /// The entries of whichever setlist is currently active. All the
    /// existing setlist-building UI reads/writes through this, so it
    /// doesn't need to know multiple setlists exist at all.
    var entries: [SetlistEntry] {
        get { activeIndex.map { setlists[$0].entries } ?? [] }
        set {
            guard let idx = activeIndex else { return }
            setlists[idx].entries = newValue
        }
    }

    var activeName: String {
        get { activeIndex.map { setlists[$0].name } ?? "" }
        set {
            guard let idx = activeIndex else { return }
            setlists[idx].name = newValue
        }
    }

    var transitions: [TransitionScore?] {
        guard entries.count > 1 else { return [] }
        return zip(entries, entries.dropFirst()).map { $0.track.transition(to: $1.track) }
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        entries.move(fromOffsets: source, toOffset: destination)
    }

    func add(_ track: Track) {
        guard !entries.contains(where: { $0.track.id == track.id }) else { return }
        entries.append(SetlistEntry(track: track))
    }

    func remove(_ track: Track) {
        entries.removeAll { $0.track.id == track.id }
    }

    func togglePin(_ track: Track) {
        guard let idx = entries.firstIndex(where: { $0.track.id == track.id }) else { return }
        entries[idx].pinned.toggle()
    }

    // MARK: - Multiple setlists

    @discardableResult
    func createSetlist(name: String) -> SavedSetlist {
        let new = SavedSetlist(name: name)
        setlists.append(new)
        activeId = new.id
        return new
    }

    func deleteSetlist(_ id: String) {
        setlists.removeAll { $0.id == id }
        if setlists.isEmpty {
            createSetlist(name: "My Set")
        } else if activeId == id {
            activeId = setlists.first?.id
        }
    }

    func renameSetlist(_ id: String, to name: String) {
        guard let idx = setlists.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        setlists[idx].name = trimmed.isEmpty ? setlists[idx].name : trimmed
    }

    func duplicateSetlist(_ id: String) {
        guard let source = setlists.first(where: { $0.id == id }) else { return }
        var copy = source
        copy.id = UUID().uuidString
        copy.name = "\(source.name) copy"
        copy.createdAt = Date()
        setlists.append(copy)
        activeId = copy.id
    }
}

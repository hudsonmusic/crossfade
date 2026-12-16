import AppKit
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
    /// A working set that hasn't been saved yet. Never written to disk;
    /// the app starts each launch with a fresh one.
    var isDraft: Bool? = nil

    var unsaved: Bool { isDraft == true }
}

@MainActor
final class SetlistStore: ObservableObject {
    @Published var setlists: [SavedSetlist] = [] {
        didSet {
            // Saved sets autosave as you edit them; drafts stay in memory.
            let saved = setlists.filter { !$0.unsaved }
            if saved != oldValue.filter({ !$0.unsaved }) {
                Persistence.save(saved, to: Persistence.setlistsFile)
            }
        }
    }
    @Published var activeId: String?

    init() {
        if let saved = Persistence.load([SavedSetlist].self, from: Persistence.setlistsFile) {
            // Possibly empty: you deleted every set. Don't resurrect the
            // legacy file below in that case.
            setlists = saved
        } else if !FileManager.default.fileExists(atPath: Persistence.setlistsFile.path),
                  let legacyEntries = Persistence.load([SetlistEntry].self, from: Persistence.setlistFile) {
            // One-time migration from the old single-setlist file, only
            // when there's no sets file at all yet.
            setlists = [SavedSetlist(name: "My Set", entries: legacyEntries)]
        }
        // Drop empty placeholder sets left by older versions ("My Set").
        setlists.removeAll { $0.entries.isEmpty && $0.name == "My Set" }

        // Every launch starts clean: a fresh, unsaved set. Saved sets are
        // one click away in the setlist menu.
        startFreshSet()
        Self.shared = self
    }

    // MARK: - Drafts

    /// The app's one store, for the quit / window-close prompt.
    static weak var shared: SetlistStore?

    /// Asks about each unsaved set with tracks: Save (with a name) /
    /// Don't Save / Cancel. Returns false if the user cancelled.
    func confirmUnsavedBeforeClosing() -> Bool {
        for draft in unsavedWithTracks {
            let alert = NSAlert()
            alert.messageText = "Save this set before closing?"
            alert.informativeText = "It has \(draft.entries.count) track\(draft.entries.count == 1 ? "" : "s"). Unsaved sets are cleared when Crossfade closes, so it opens fresh next time."
            let field = NSTextField(string: suggestedName())
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            field.placeholderString = "Set name"
            alert.accessoryView = field
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Don't Save")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                save(draft.id, as: field.stringValue)
            case .alertSecondButtonReturn:
                setlists.removeAll { $0.id == draft.id }
            default:
                return false
            }
        }
        return true
    }

    var activeIsUnsaved: Bool { activeSetlist?.unsaved == true }

    /// Unsaved sets that have tracks in them (would be lost on quit).
    var unsavedWithTracks: [SavedSetlist] { setlists.filter { $0.unsaved && !$0.entries.isEmpty } }

    /// Switch to an empty unsaved set (reusing one if it's already empty).
    func startFreshSet() {
        if let empty = setlists.first(where: { $0.unsaved && $0.entries.isEmpty }) {
            activeId = empty.id
            return
        }
        let draft = SavedSetlist(name: "New Set", isDraft: true)
        setlists.append(draft)
        activeId = draft.id
    }

    /// Save a set (the active one by default) under a name.
    func save(_ id: String? = nil, as name: String) {
        guard let id = id ?? activeId, let idx = setlists.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        setlists[idx].name = trimmed.isEmpty ? "Untitled Set" : trimmed
        setlists[idx].isDraft = nil
    }

    /// Next free default name for a new set, e.g. "Set – Dec 15".
    func suggestedName() -> String {
        let f = DateFormatter(); f.dateFormat = "MMM d"
        let base = "Set – \(f.string(from: Date()))"
        var name = base, n = 2
        while setlists.contains(where: { !$0.unsaved && $0.name == name }) { name = "\(base) (\(n))"; n += 1 }
        return name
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

    /// Adds `track` at a position (or moves it there if it's in the set).
    func insert(_ track: Track, at index: Int) {
        var list = entries
        let existing = list.firstIndex { $0.track.id == track.id }.map { list.remove(at: $0) }
        list.insert(existing ?? SetlistEntry(track: track), at: max(0, min(index, list.count)))
        entries = list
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
        if activeId == id || setlists.isEmpty {
            startFreshSet()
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
        copy.isDraft = nil
        setlists.append(copy)
        activeId = copy.id
    }
}

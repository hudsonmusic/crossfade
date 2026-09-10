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

final class SetlistStore: ObservableObject {
    @Published var entries: [SetlistEntry] = [] {
        didSet { Persistence.save(entries, to: Persistence.setlistFile) }
    }

    init() {
        if let saved = Persistence.load([SetlistEntry].self, from: Persistence.setlistFile) {
            entries = saved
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
}

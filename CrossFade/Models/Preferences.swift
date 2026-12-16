import SwiftUI

/// Every user preference, stored in UserDefaults via @AppStorage. Views
/// read them with `@AppStorage(Prefs.x)`; non-view code with `Prefs.value`.
nonisolated enum Prefs {
    // Playback
    static let autoPlay = "pref.autoPlay"                      // Bool, false
    static let previewStart = "pref.previewStart"              // PreviewStart, .beginning
    static let keepPlayingOnArrow = "pref.keepPlayingOnArrow"  // Bool, true
    static let playerStyle = "pref.playerStyle"                // PlayerStyle, .compact
    static let deckZoomBars = "pref.deckZoomBars"              // Int, 16
    // Library
    static let keyNotation = "pref.keyNotation"                // KeyNotation, .camelot
    static let mixableBpmRange = "pref.mixableBpmRange"        // Double (BPM), 6
    static let showGenre = "pref.showGenre"                    // Bool, true
    static let compactRows = "pref.compactRows"                // Bool, false
    static let cleanNames = "pref.cleanNames"                  // Bool, true
    static let showArtwork = "pref.showArtwork"                // Bool, true
    // Analysis
    static let autoAnalyze = "pref.autoAnalyze"                // Bool, true
    static let buildSoundProfiles = "pref.buildSoundProfiles"  // Bool, true
    static let analysisCPU = "pref.analysisCPU"                // AnalysisCPU, .balanced
    static let autoMusicBrainz = "pref.autoMusicBrainz"        // Bool, false
    // Mixing
    static let minBlendBars = "pref.minBlendBars"              // Int, 4
    static let showMixPlans = "pref.showMixPlans"              // Bool, true
    static let suggestKeyMatch = "pref.suggestKeyMatch"        // Bool, false
    static let suggestBpmMatch = "pref.suggestBpmMatch"        // Bool, false
    // Appearance
    static let accent = "pref.accent"                          // AccentChoice, .violet
    // Updates
    static let autoUpdate = "pref.autoUpdate"                  // Bool, true

    static func bool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }

    static func string(_ key: String) -> String? { UserDefaults.standard.string(forKey: key) }
}

enum PlayerStyle: String, CaseIterable, Identifiable {
    case compact, deck
    var id: String { rawValue }
    var label: String {
        switch self {
        case .compact: return "Compact"
        case .deck: return "Deck (Rekordbox-style)"
        }
    }
    static var current: PlayerStyle { PlayerStyle(rawValue: Prefs.string(Prefs.playerStyle) ?? "") ?? .compact }
}

enum PreviewStart: String, CaseIterable, Identifiable {
    case beginning, firstDrop, mixIn, oneMinute
    var id: String { rawValue }
    var label: String {
        switch self {
        case .beginning: return "Beginning"
        case .firstDrop: return "First drop / chorus"
        case .mixIn: return "End of intro"
        case .oneMinute: return "1:00 in"
        }
    }

    /// Where to start a preview of `track`, in seconds (phrase-aware
    /// options fall back to the beginning when there are no phrases).
    func startTime(for track: Track) -> TimeInterval {
        let phrases = track.phrases ?? []
        switch self {
        case .beginning:
            return 0
        case .oneMinute:
            return min(60, max(0, (track.durationSeconds ?? 60) - 5))
        case .firstDrop:
            return phrases.first { $0.kind == "drop" }?.start ?? 0
        case .mixIn:
            return phrases.first { $0.kind != "intro" }?.start ?? 0
        }
    }
}

enum KeyNotation: String, CaseIterable, Identifiable {
    case camelot, openKey, musical
    var id: String { rawValue }
    var label: String {
        switch self {
        case .camelot: return "Camelot (8A)"
        case .openKey: return "Open Key (1m)"
        case .musical: return "Musical (Am)"
        }
    }

    private static let minorNames = ["G#m", "D#m", "A#m", "Fm", "Cm", "Gm", "Dm", "Am", "Em", "Bm", "F#m", "C#m"]
    private static let majorNames = ["B", "F#", "Db", "Ab", "Eb", "Bb", "F", "C", "G", "D", "A", "E"]

    func format(_ key: CamelotKey) -> String {
        switch self {
        case .camelot:
            return key.description
        case .openKey:
            // Open Key = Camelot shifted by 7 positions; d = major, m = minor.
            let n = (key.number + 6) % 12 + 1
            return "\(n)\(key.isMajor ? "d" : "m")"
        case .musical:
            let names = key.isMajor ? Self.majorNames : Self.minorNames
            return names[(key.number - 1) % 12]
        }
    }
}

enum AnalysisCPU: String, CaseIterable, Identifiable {
    case light, balanced, max
    var id: String { rawValue }
    var label: String {
        switch self {
        case .light: return "Light (2 cores, stays quiet)"
        case .balanced: return "Balanced"
        case .max: return "Maximum (all cores)"
        }
    }

    /// Worker processes for the engine (nil = engine default).
    var workers: Int? {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        switch self {
        case .light: return 2
        case .balanced: return nil
        case .max: return Swift.max(1, cores - 1)
        }
    }
}

nonisolated enum AccentChoice: String, CaseIterable, Identifiable {
    case teal, orange, violet, lime, pink
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .teal: return Color(red: 0.24, green: 0.86, blue: 0.80)
        case .orange: return Color(red: 1.00, green: 0.55, blue: 0.20)
        case .violet: return Color(red: 0.62, green: 0.48, blue: 1.00)
        case .lime: return Color(red: 0.70, green: 0.92, blue: 0.25)
        case .pink: return Color(red: 1.00, green: 0.38, blue: 0.62)
        }
    }

    static var current: AccentChoice {
        AccentChoice(rawValue: Prefs.string(Prefs.accent) ?? "") ?? .violet
    }
}

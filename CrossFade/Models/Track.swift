import Foundation

/// Camelot Wheel key notation (e.g. "8A", "8B") used for harmonic mixing.
/// Numbers 1-12 are the wheel position; "A" = minor, "B" = major.
/// Two keys are harmonically compatible if they share the same number
/// (relative major/minor), are adjacent numbers with the same letter
/// (+/-1 semitone shift), or are identical.
struct CamelotKey: Codable, Hashable, CustomStringConvertible {
    var number: Int   // 1...12
    var isMajor: Bool // true = "B", false = "A"

    var description: String { "\(number)\(isMajor ? "B" : "A")" }

    /// 0 = identical/perfect, higher = more clash. Not a true metric distance,
    /// just a monotonic compatibility score used by the sequencer.
    func distance(to other: CamelotKey) -> Double {
        if self == other { return 0 }
        if number == other.number && isMajor != other.isMajor { return 1 } // relative major/minor
        let wheelDelta = min(abs(number - other.number), 12 - abs(number - other.number))
        if wheelDelta == 1 && isMajor == other.isMajor { return 1.5 } // adjacent on wheel
        if wheelDelta == 1 { return 2.5 } // adjacent + mode change
        return 3.0 + Double(wheelDelta) // everything else scales with wheel distance
    }
}

/// Hand-picked DSP-derived "vibe" descriptors, each roughly 0...1.
/// See PythonEngine/engine/vibe.py for how these are computed.
struct VibeProfile: Codable, Hashable {
    var energy: Double          // RMS / dynamic intensity
    var percussiveness: Double  // onset density, harmonic/percussive ratio
    var density: Double         // how "full"/layered the arrangement is (low = minimal)
    var brightness: Double      // spectral centroid (low = dark/deep, high = bright)

    /// Simple Euclidean distance over the 4-dim vibe vector.
    func distance(to other: VibeProfile) -> Double {
        let d = [
            energy - other.energy,
            percussiveness - other.percussiveness,
            density - other.density,
            brightness - other.brightness
        ]
        return sqrt(d.reduce(0) { $0 + $1 * $1 })
    }
}

struct Track: Codable, Identifiable, Hashable {
    var id: String            // stable id (e.g. file path or Rekordbox track id)
    var title: String
    var artist: String
    var filePath: String
    var bpm: Double?
    var key: CamelotKey?
    var vibe: VibeProfile?
    /// Genre/style label from Essentia's Discogs-EffNet classifier
    /// (e.g. "Electronic – Deep House"), when genre detection is
    /// available - nil for Rekordbox imports (not computed there) or
    /// when the local genre model isn't installed/downloaded.
    var genre: String?
    var source: TrackSource
    var durationSeconds: Double?

    enum TrackSource: String, Codable {
        case rekordbox
        case analyzedLocally
        case unanalyzed
    }

    var isAnalyzed: Bool { bpm != nil && key != nil && vibe != nil }
}

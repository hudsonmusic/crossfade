import Foundation

/// Release info from MusicBrainz (see engine/musicbrainz.py). `matched`
/// false means "looked up, not in MusicBrainz" - not retried.
struct MusicBrainzInfo: Codable, Hashable {
    var matched: Bool
    var mbid: String?
    var release: String?
    var year: Int?
    var label: String?
    var genres: [String]?

    var url: URL? { mbid.map { URL(string: "https://musicbrainz.org/recording/\($0)")! } }
}

/// One "Sounds Like" result.
struct SimilarTrack: Identifiable, Hashable {
    var track: Track
    var score: Double
    var reasons: [String]
    var id: String { track.id }
}

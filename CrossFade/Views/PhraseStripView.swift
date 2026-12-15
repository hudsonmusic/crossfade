import SwiftUI

extension Phrase {
    /// One color per mixing category, consistent everywhere phrases show.
    var color: Color {
        switch kind {
        case "intro": return Color(hue: 0.58, saturation: 0.45, brightness: 0.75)
        case "build": return Color(hue: 0.13, saturation: 0.75, brightness: 0.9)
        case "drop": return Color(hue: 0.02, saturation: 0.7, brightness: 0.9)
        case "breakdown": return Color(hue: 0.76, saturation: 0.5, brightness: 0.8)
        case "outro": return Color(hue: 0.58, saturation: 0.3, brightness: 0.6)
        default: return Color(hue: 0.47, saturation: 0.55, brightness: 0.75) // groove
        }
    }
}

/// Rekordbox phrases as colored blocks along a track's timeline - aligned
/// with the waveform above it when given the same duration.
struct PhraseStripView: View {
    let phrases: [Phrase]
    /// Total length the strip spans (the track's duration).
    let duration: Double
    /// Optional marker (e.g. where to bring the next track in).
    var marker: Double? = nil

    var body: some View {
        GeometryReader { geo in
            let total = max(duration, phrases.last?.end ?? 0, 1)
            ZStack(alignment: .topLeading) {
                ForEach(Array(phrases.enumerated()), id: \.offset) { _, phrase in
                    let x = geo.size.width * phrase.start / total
                    let w = max(1, geo.size.width * (phrase.end - phrase.start) / total - 1)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(phrase.color.opacity(0.85))
                        .frame(width: w, height: geo.size.height)
                        .offset(x: x)
                        .help("\(phrase.label) · \(phrase.bars) bars · \(formatTime(phrase.start))")
                }
                if let marker {
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2, height: geo.size.height + 4)
                        .offset(x: geo.size.width * marker / total - 1, y: -2)
                }
            }
        }
    }
}

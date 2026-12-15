import SwiftUI

/// Detail pane for whatever track is currently selected/previewing:
/// full BPM/key/genre, all four vibe dimensions, duration, source, and
/// file path - the compact library/setlist rows deliberately don't show
/// all of this, this is where you go look at it.
struct TrackInspectorView: View {
    @EnvironmentObject var library: LibraryStore
    let track: Track?

    var body: some View {
        ScrollView {
            if let track = track.map(library.latest) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        TrackArt(track: track, size: 64, glow: true, embedded: true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title).font(.system(size: 16, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                            Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.bottom, 2)

                    HStack(spacing: 8) {
                        StatTile(title: "BPM") {
                            Text(track.bpm.map { String(format: abs($0 - $0.rounded()) < 0.05 ? "%.0f" : "%.1f", $0) } ?? "—")
                                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                        }
                        StatTile(title: "Key") {
                            KeyBadge(key: track.key, large: true)
                        }
                        StatTile(title: "Energy") {
                            HStack(spacing: 6) {
                                Text(track.vibe.map { "\(Int(($0.energy * 100).rounded()))" } ?? "—")
                                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                                EnergyMeter(energy: track.vibe?.energy)
                            }
                        }
                    }

                    InspectorSection(title: "Analysis") {
                        InspectorRow(label: "Genre", value: track.genre ?? "—")
                        InspectorRow(label: "Source", value: sourceLabel)
                    }

                    if let vibe = track.vibe {
                        InspectorSection(title: "Vibe") {
                            VibeBar(label: "Energy", value: vibe.energy)
                            VibeBar(label: "Percussiveness", value: vibe.percussiveness)
                            VibeBar(label: "Density", value: vibe.density)
                            VibeBar(label: "Brightness", value: vibe.brightness)
                        }
                    }

                    if let phrases = track.phrases, !phrases.isEmpty {
                        InspectorSection(title: "Phrases" + (track.phraseMood.map { " · \($0) mood" } ?? "")) {
                            PhraseStripView(phrases: phrases, duration: track.durationSeconds ?? phrases.last?.end ?? 0)
                                .frame(height: 10)
                                .padding(.bottom, 4)
                            ForEach(Array(phrases.enumerated()), id: \.offset) { _, phrase in
                                HStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 2).fill(phrase.color).frame(width: 8, height: 8)
                                    Text(phrase.label).font(.caption)
                                    Spacer()
                                    Text("\(phrase.bars) bars").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    Text(formatTime(phrase.start)).font(.caption.monospacedDigit())
                                        .frame(width: 38, alignment: .trailing)
                                }
                            }
                        }
                    }

                    InspectorSection(title: "Sounds Like") {
                        SoundsLikeView(track: track)
                    }

                    if let mb = track.musicBrainz {
                        InspectorSection(title: "Release") {
                            if mb.matched {
                                if let release = mb.release {
                                    InspectorRow(label: "Release", value: release)
                                }
                                if let label = mb.label {
                                    InspectorRow(label: "Label", value: label)
                                }
                                if let year = mb.year {
                                    InspectorRow(label: "Year", value: String(year))
                                }
                                if let genres = mb.genres, !genres.isEmpty {
                                    InspectorRow(label: "Tags", value: genres.joined(separator: ", "))
                                }
                                if let url = mb.url {
                                    Link("View on MusicBrainz", destination: url).font(.caption)
                                }
                            } else {
                                Text("Not found on MusicBrainz (common for promos, edits and bootlegs).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        Button("Look Up on MusicBrainz") { library.startMusicBrainzLookup([track]) }
                            .controlSize(.small)
                            .disabled(library.isLookingUpMusicBrainz)
                            .help("Fetches label, release and year. Sends only artist and title.")
                    }

                    InspectorSection(title: "File") {
                        if let album = track.album { InspectorRow(label: "Album", value: album) }
                        if let label = track.label { InspectorRow(label: "Label", value: label) }
                        if let year = track.year, year > 0 { InspectorRow(label: "Year", value: String(year)) }
                        InspectorRow(label: "Duration", value: durationString)
                        if let original = track.originalTitle {
                            InspectorRow(label: "Original name", value: original)
                        }
                        Text(track.filePath.isEmpty ? "No local file" : track.filePath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !track.isAnalyzed {
                        Label("Not fully analyzed yet", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(16)
            } else {
                ContentUnavailableView(
                    "No Track Selected",
                    systemImage: "info.circle",
                    description: Text("Click a track in the Library or Setlist to see its details here.")
                )
                .padding(.top, 40)
            }
        }
    }

    private var sourceLabel: String {
        switch track?.source {
        case .rekordbox: return "Rekordbox"
        case .analyzedLocally: return "Analyzed locally"
        case .unanalyzed, .none: return "Unanalyzed"
        }
    }

    private var durationString: String {
        guard let seconds = track?.durationSeconds, seconds.isFinite, seconds > 0 else { return "—" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel(title: title)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(padding: 10)
    }
}

private struct StatTile<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(title: title)
            content.frame(height: 26, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(padding: 9)
    }
}

private struct InspectorRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .font(.subheadline)
    }
}

private struct VibeBar: View {
    let label: String
    let value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.0f%%", value * 100)).font(.caption.monospacedDigit())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: max(2, geo.size.width * CGFloat(min(max(value, 0), 1))))
                }
            }
            .frame(height: 6)
        }
    }
}
